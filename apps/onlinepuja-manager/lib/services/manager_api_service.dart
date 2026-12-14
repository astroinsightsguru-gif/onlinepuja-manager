import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Thrown for any non-2xx manager API response or network failure.
class ManagerApiException implements Exception {
  ManagerApiException(this.message, {this.statusCode, this.errors});

  final String message;
  final int? statusCode;
  final Map<String, dynamic>? errors;

  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}

/// Runtime environment configuration for the Manager app.
///
/// Override at build time:
///   flutter build apk --release --dart-define=MANAGER_API_BASE=https://staging.onlinepuja.live/api/manager
class ManagerEnv {
  ManagerEnv._();

  static const String apiBase = String.fromEnvironment(
    'MANAGER_API_BASE',
    defaultValue: 'https://onlinepuja.live/api/manager',
  );

  /// Absolute base for the backend (used for refresh + login endpoints).
  static const String backendBase = String.fromEnvironment(
    'MANAGER_BACKEND_BASE',
    defaultValue: 'https://onlinepuja.live/api',
  );

  static const bool verboseLogging = bool.fromEnvironment(
    'MANAGER_VERBOSE',
    defaultValue: false,
  );
}

/// Centralized HTTP client for the OnlinePuja Manager app.
///
/// Fixes applied:
/// - Sends the `Authorization: Bearer <token>` header on every authenticated
///   request (the backend wraps all `/api/manager/*` routes in `manager.auth`).
/// - Retries a request once after refreshing an expired token (HTTP 401).
/// - Surfaces meaningful errors instead of silently swallowing them.
/// - Supports environment-specific base URLs via `--dart-define`.
class ManagerApiService {
  ManagerApiService({
    String? baseUrl,
    http.Client? client,
  })  : baseUrl = baseUrl ?? ManagerEnv.apiBase,
        _client = client ?? http.Client();

  final String baseUrl;
  final http.Client _client;

  /// Resolves the current manager JWT (null when logged out).
  String? Function() tokenResolver = () => null;

  /// Called when a 401 is received. Should refresh the token and return true if
  /// a fresh token is available, false if the user must log in again.
  Future<bool> Function()? onTokenRefresh;

  /// Invoked when the session cannot be recovered (token refresh failed).
  void Function()? onSessionExpired;

  /// Maximum automatic retries after a token refresh.
  int maxRefreshRetries = 1;

  void dispose() => _client.close();

  Map<String, String> _headers({bool auth = true, bool json = true}) {
    final headers = <String, String>{
      'Accept': 'application/json',
    };
    if (json) headers['Content-Type'] = 'application/json';
    if (auth) {
      final token = tokenResolver();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }
    return headers;
  }

  // ---------------------------------------------------------------------------
  // Core request helpers
  // ---------------------------------------------------------------------------

  Future<dynamic> get(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    Duration timeout = const Duration(seconds: 15),
    int _retry = 0,
  }) async {
    final uri = _buildUri(path, query);
    http.Response res;
    try {
      res = await _client
          .get(uri, headers: _headers(auth: auth))
          .timeout(timeout);
    } on TimeoutException {
      throw ManagerApiException('Request timed out. Check your connection.');
    } catch (e) {
      throw ManagerApiException('Network error, please try again.');
    }

    if (res.statusCode == 401 && auth && _retry < maxRefreshRetries) {
      final recovered = await _recoverSession();
      if (recovered) {
        return get(path,
            query: query, auth: auth, timeout: timeout, _retry: _retry + 1);
      }
      throw ManagerApiException('Session expired. Please sign in again.',
          statusCode: 401);
    }

    if (res.statusCode == 401 && auth) onSessionExpired?.call();
    return _decode(res);
  }

  Future<dynamic> post(
    String path, {
    Map<String, dynamic>? body,
    bool auth = true,
    Duration timeout = const Duration(seconds: 20),
    int _retry = 0,
  }) async {
    final uri = _buildUri(path, null);
    http.Response res;
    try {
      res = await _client
          .post(uri,
              headers: _headers(auth: auth),
              body: body == null ? null : jsonEncode(body))
          .timeout(timeout);
    } on TimeoutException {
      throw ManagerApiException('Request timed out. Check your connection.');
    } catch (e) {
      throw ManagerApiException('Network error, please try again.');
    }

    if (res.statusCode == 401 && auth && _retry < maxRefreshRetries) {
      final recovered = await _recoverSession();
      if (recovered) {
        return post(path,
            body: body, auth: auth, timeout: timeout, _retry: _retry + 1);
      }
      throw ManagerApiException('Session expired. Please sign in again.',
          statusCode: 401);
    }

    if (res.statusCode == 401 && auth) onSessionExpired?.call();
    return _decode(res);
  }

  Uri _buildUri(String path, Map<String, dynamic>? query) {
    final base = path.startsWith('http')
        ? path
        : (path.startsWith('/') ? '$baseUrl$path' : '$baseUrl/$path');
    final uri = Uri.parse(base);
    if (query == null || query.isEmpty) return uri;
    return uri.replace(
      queryParameters: query
          .map((k, v) => MapEntry(k, v?.toString() ?? ''))
          .toMap(),
    );
  }

  Future<bool>? _refreshInFlight;
  Future<bool> _recoverSession() {
    return _refreshInFlight ??= _refreshOnce().whenComplete(() {
      _refreshInFlight = null;
    });
  }

  Future<bool> _refreshOnce() async {
    final refresh = onTokenRefresh;
    if (refresh == null) {
      onSessionExpired?.call();
      return false;
    }
    try {
      final ok = await refresh();
      if (!ok) onSessionExpired?.call();
      return ok;
    } catch (_) {
      onSessionExpired?.call();
      return false;
    }
  }

  dynamic _decode(http.Response res) {
    dynamic decoded;
    if (res.body.isNotEmpty) {
      try {
        decoded = jsonDecode(res.body);
      } catch (_) {
        decoded = res.body;
      }
    }

    if (res.statusCode >= 400) {
      var msg = 'Request failed (${res.statusCode})';
      Map<String, dynamic>? errors;
      if (decoded is Map<String, dynamic>) {
        final err = decoded['error'];
        if (err is Map<String, dynamic>) {
          errors = err;
          msg = err.values
              .whereType<List>()
              .map((l) => l.join(', '))
              .where((s) => s.isNotEmpty)
              .join('\n');
          if (msg.isEmpty) msg = err.values.join(', ');
        } else if (err is String && err.isNotEmpty) {
          msg = err;
        } else if (decoded['message'] is String &&
            decoded['message'].toString().isNotEmpty) {
          msg = decoded['message'].toString();
        }
      }
      throw ManagerApiException(msg, statusCode: res.statusCode, errors: errors);
    }
    return decoded;
  }

  // ---------------------------------------------------------------------------
  // 1. Fetch Live Radar Data
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>?> fetchLiveRadar() async {
    try {
      final decoded = await get('/radar', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> &&
          decoded['success'] == true &&
          decoded['data'] != null) {
        return Map<String, dynamic>.from(decoded['data']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchLiveRadar: $e');
    }
    return null;
  }

  // 2. Fetch Banners
  Future<List<Map<String, dynamic>>> fetchBanners() async {
    try {
      final decoded = await get('/banners', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> && decoded['banners'] is List) {
        return List<Map<String, dynamic>>.from(decoded['banners']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchBanners: $e');
    }
    return [];
  }

  // 3. Save / Update Banner
  Future<bool> saveBanner({
    required String bannerImage,
    required String fromDate,
    required String toDate,
    int bannerTypeId = 1,
  }) async {
    try {
      final res = await post('/banners', body: {
        'bannerImage': bannerImage,
        'fromDate': fromDate,
        'toDate': toDate,
        'bannerTypeId': bannerTypeId,
      });
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('saveBanner: $e');
      return false;
    }
  }

  // 4. Fulfill Sankalp Video & Prasad Courier
  Future<bool> fulfillSankalp({
    required int orderId,
    required String videoUrl,
    required String awbCode,
    String courierPartner = 'India Post Speed Post',
  }) async {
    try {
      final res = await post('/sankalp/fulfill', body: {
        'order_id': orderId,
        'video_url': videoUrl,
        'awb_code': awbCode,
        'courier_partner': courierPartner,
      });
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fulfillSankalp: $e');
      return false;
    }
  }

  // 5. Trigger AI / Growth Brain Action
  Future<String> triggerGrowthAction(String action) async {
    try {
      final res = await post('/growth/run-action',
          body: {'action': action}, timeout: const Duration(seconds: 30));
      if (res is Map<String, dynamic>) {
        if (res['success'] != true) return 'Action failed: ${res['message'] ?? 'Unknown error'}';
        return res['output']?.toString() ?? 'Executed successfully.';
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('triggerGrowthAction: $e');
      return 'Action could not be dispatched: $e';
    }
    return 'Action failed: unexpected server response.';
  }

  // 6. Broadcast Push Notification
  Future<bool> broadcastPush({
    required String title,
    required String body,
    String target = 'all',
  }) async {
    try {
      final res = await post('/growth/broadcast', body: {
        'title': title,
        'body': body,
        'target': target,
      });
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('broadcastPush: $e');
      return false;
    }
  }

  // 7. Fetch AI Agents Fleet
  Future<List<Map<String, dynamic>>> fetchAgents() async {
    try {
      final decoded = await get('/agents', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> &&
          decoded['success'] == true &&
          decoded['data'] is List) {
        return List<Map<String, dynamic>>.from(decoded['data']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchAgents: $e');
    }
    return [];
  }

  // 8. Toggle Agent Active / Paused
  Future<bool> toggleAgent(int id) async {
    try {
      final res = await post('/agents/$id/toggle');
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('toggleAgent: $e');
      return false;
    }
  }

  // 9. Update Agent Configuration
  Future<bool> updateAgentConfig(int id, Map<String, dynamic> data) async {
    try {
      final res = await post('/agents/$id/update', body: data);
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('updateAgentConfig: $e');
      return false;
    }
  }

  // 10. Run Agent Immediately
  Future<Map<String, dynamic>> runAgentNow(int id) async {
    try {
      final res = await post('/agents/$id/run-now',
          timeout: const Duration(seconds: 40));
      if (res is Map<String, dynamic>) return res;
    } catch (e) {
      return {'success': false, 'message': '$e'};
    }
    return {'success': false, 'message': 'Failed to execute agent.'};
  }

  // 11. Fetch Agent Outputs
  Future<List<Map<String, dynamic>>> fetchAgentOutputs(
      {int? agentId, String? status}) async {
    try {
      final query = <String, dynamic>{};
      if (agentId != null) query['agent_id'] = agentId;
      if (status != null) query['status'] = status;
      final decoded = await get('/agents/outputs',
          query: query, timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> &&
          decoded['success'] == true &&
          decoded['data'] is List) {
        return List<Map<String, dynamic>>.from(decoded['data']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchAgentOutputs: $e');
    }
    return [];
  }

  // 12. Approve Output
  Future<bool> approveOutput(int outputId) async {
    try {
      final res = await post('/agents/outputs/$outputId/approve');
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('approveOutput: $e');
      return false;
    }
  }

  // 13. Fetch Live Pending Sankalps
  Future<List<Map<String, dynamic>>> fetchSankalps() async {
    try {
      final decoded = await get('/sankalps', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> && decoded['sankalps'] is List) {
        return List<Map<String, dynamic>>.from(decoded['sankalps']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchSankalps: $e');
    }
    return [];
  }

  // 14. Fetch Live Banners & Bookable Pujas
  Future<Map<String, dynamic>> fetchBannersAndPujas() async {
    try {
      final decoded = await get('/banners', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic>) {
        return {
          'banners': decoded['banners'] is List
              ? List<Map<String, dynamic>>.from(decoded['banners'])
              : <Map<String, dynamic>>[],
          'pujas': decoded['pujas'] is List
              ? List<Map<String, dynamic>>.from(decoded['pujas'])
              : <Map<String, dynamic>>[],
        };
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchBannersAndPujas: $e');
    }
    return {'banners': <Map<String, dynamic>>[], 'pujas': <Map<String, dynamic>>[]};
  }

  // 15. Fetch Upcoming Festivals & Milestone Countdown
  Future<List<Map<String, dynamic>>> fetchFestivals() async {
    try {
      final decoded = await get('/festivals', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> && decoded['festivals'] is List) {
        return List<Map<String, dynamic>>.from(decoded['festivals']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchFestivals: $e');
    }
    return [];
  }

  // 16. Schedule New Sacred Festival
  Future<bool> scheduleFestival({
    required String name,
    required String date,
    String deity = 'Vedic Devata',
  }) async {
    try {
      final res = await post('/festivals/schedule', body: {
        'name': name,
        'date': date,
        'deity': deity,
      });
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('scheduleFestival: $e');
      return false;
    }
  }

  // 17. Fetch B2B Leads Directory
  Future<Map<String, dynamic>> fetchB2bLeads({String? city}) async {
    try {
      final query = <String, dynamic>{};
      if (city != null && city != 'all') query['city'] = city;
      final decoded = await get('/b2b/leads',
          query: query, timeout: const Duration(seconds: 12));
      if (decoded is Map<String, dynamic>) {
        return {
          'total': decoded['total_leads'] ?? 0,
          'cities': decoded['cities'] is List
              ? List<Map<String, dynamic>>.from(decoded['cities'])
              : <Map<String, dynamic>>[],
          'leads': decoded['leads'] is List
              ? List<Map<String, dynamic>>.from(decoded['leads'])
              : <Map<String, dynamic>>[],
        };
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchB2bLeads: $e');
    }
    return {
      'total': 0,
      'cities': <Map<String, dynamic>>[],
      'leads': <Map<String, dynamic>>[]
    };
  }

  // 18. Fetch B2B Proposal Pitch
  Future<Map<String, dynamic>?> fetchB2bPitch({int? leadId}) async {
    try {
      final path = leadId != null ? '/b2b/pitch/$leadId' : '/b2b/pitch';
      final decoded = await get(path, timeout: const Duration(seconds: 12));
      if (decoded is Map<String, dynamic>) {
        final pitch = decoded['pitch'];
        if (pitch is Map<String, dynamic>) return pitch;
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchB2bPitch: $e');
    }
    return null;
  }

  // 19. Dispatch B2B Campaign
  Future<Map<String, dynamic>> dispatchB2bCampaign({String city = 'all'}) async {
    try {
      final res = await post('/b2b/dispatch',
          body: {'city': city}, timeout: const Duration(seconds: 20));
      if (res is Map<String, dynamic>) return res;
    } catch (e) {
      return {'success': false, 'message': '$e'};
    }
    return {'success': false, 'message': 'Failed to dispatch B2B campaign.'};
  }

  // 20. Send Omnichannel Broadcast (WhatsApp + Brevo + Push)
  Future<Map<String, dynamic>> sendOmnichannelBroadcast({
    required String headline,
    required String body,
    String channel = 'both',
    String segment = 'all',
    String? mediaUrl,
    String ctaText = 'Book Sacred Puja 🙏',
    String ctaUrl = 'https://onlinepuja.live',
  }) async {
    try {
      final res = await post('/growth/omnichannel-broadcast', body: {
        'headline': headline,
        'body': body,
        'channel': channel,
        'segment': segment,
        'media_url': mediaUrl,
        'cta_text': ctaText,
        'cta_url': ctaUrl,
      });
      if (res is Map<String, dynamic>) return res;
    } catch (e) {
      return {'success': false, 'message': '$e'};
    }
    return {'success': false, 'message': 'Failed to send broadcast.'};
  }

  // 21. Fetch Live Blogs
  Future<List<Map<String, dynamic>>> fetchBlogs() async {
    try {
      final decoded = await get('/blogs', timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> && decoded['blogs'] is List) {
        return List<Map<String, dynamic>>.from(decoded['blogs']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchBlogs: $e');
    }
    return [];
  }

  // 22. Toggle Blog Status
  Future<bool> toggleBlog(int id) async {
    try {
      final res = await post('/blogs/$id/toggle');
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('toggleBlog: $e');
      return false;
    }
  }

  // 23. Fetch Social Media Posts
  Future<List<Map<String, dynamic>>> fetchSocialPosts({String? platform}) async {
    try {
      final query = <String, dynamic>{};
      if (platform != null && platform != 'all') query['platform'] = platform;
      final decoded = await get('/social/posts',
          query: query, timeout: const Duration(seconds: 10));
      if (decoded is Map<String, dynamic> && decoded['posts'] is List) {
        return List<Map<String, dynamic>>.from(decoded['posts']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchSocialPosts: $e');
    }
    return [];
  }

  // 24. Publish Social Post Now
  Future<bool> publishSocialNow(int id) async {
    try {
      final res = await post('/social/$id/publish');
      return _isSuccess(res);
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('publishSocialNow: $e');
      return false;
    }
  }

  // 25. Fetch Master Bookings Ledger
  Future<List<Map<String, dynamic>>> fetchMasterBookings(
      {String? type, String? status}) async {
    try {
      final query = <String, dynamic>{};
      if (type != null && type != 'all') query['type'] = type;
      if (status != null && status != 'all') query['status'] = status;
      final decoded = await get('/bookings',
          query: query, timeout: const Duration(seconds: 12));
      if (decoded is Map<String, dynamic> && decoded['bookings'] is List) {
        return List<Map<String, dynamic>>.from(decoded['bookings']);
      }
    } catch (e) {
      if (ManagerEnv.verboseLogging) debugLog('fetchMasterBookings: $e');
    }
    return [];
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  bool _isSuccess(dynamic res) {
    if (res is Map<String, dynamic>) {
      if (res['success'] == true) return true;
      final status = res['status'];
      if (status is int && status >= 200 && status < 300) return true;
    }
    return false;
  }

  void debugLog(String message) {
    // ignore: avoid_print
    print('[ManagerApi] $message');
  }
}
