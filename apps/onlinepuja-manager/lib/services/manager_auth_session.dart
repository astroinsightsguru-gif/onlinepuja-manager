import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'manager_api_service.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Executive Authentication & Security Session for OnlinePuja Manager
class ManagerAuthSession extends ChangeNotifier with WidgetsBindingObserver {
  final _secure = const FlutterSecureStorage();
  int _failedPins = 0;
  int _generation = 0;
  static const String _prefToken = 'op_manager_token';
  static const String _prefEmail = 'op_manager_email';
  static const String _prefName = 'op_manager_name';
  static const String _prefPin = 'op_manager_pin';
  static const String _prefIsLocked = 'op_manager_is_locked';

  static const String loginEndpoint = '${ManagerEnv.apiBase}/login';

  bool _initialized = false;
  bool _isAuthenticated = false;
  bool _isLocked = false;
  String? _token;
  String _email = 'admin@onlinepuja.live';
  String _name = 'Online Puja Admin';
  String? _masterPin;

  bool get isInitialized => _initialized;
  bool get isAuthenticated => _isAuthenticated;
  bool get isLocked => _isLocked;
  String? get token => _token;
  String get email => _email;
  String get name => _name;
  bool get hasPin => _masterPin != null && _masterPin!.isNotEmpty;

  ManagerAuthSession() {
    WidgetsBinding.instance.addObserver(this);
    _loadFromStorage();
  }

  Future<void> _loadFromStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefToken);
      await prefs.remove(_prefPin);
      _token = await _secure.read(key: _prefToken);
      _email = prefs.getString(_prefEmail) ?? 'admin@onlinepuja.live';
      _name = prefs.getString(_prefName) ?? 'Online Puja Admin';
      _masterPin = await _secure.read(key: _prefPin);
      _isLocked = _token != null;

      _isAuthenticated = _token != null && _token!.isNotEmpty;
    } catch (_) {
      _isAuthenticated = false;
    } finally {
      _initialized = true;
      notifyListeners();
    }
  }

  /// Login with Superadmin Email & Password
  Future<({bool success, String message})> loginWithPassword({
    required String email,
    required String password,
    String? setPin,
  }) async {
    try {
      final client = http.Client();
      http.Response res;
      try {
        res = await client.post(
          Uri.parse(loginEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: jsonEncode({
            'email': email.trim(),
            'password': password,
          }),
        ).timeout(const Duration(seconds: 25));
      } finally {
        client.close();
      }

      dynamic decoded;
      try {
        decoded = jsonDecode(res.body);
      } catch (e) {
        return (
          success: false,
          message: 'Server returned non-JSON response (HTTP ${res.statusCode}).',
        );
      }

      final Map<dynamic, dynamic> data = (decoded is Map) ? decoded : {};

      if (res.statusCode == 200 && data['success'] == true) {
        final token = data['token'];
        if (token is! String || token.trim().isEmpty || token == 'session_ok') {
          return (success: false, message: 'Server did not provide a valid token.');
        }
        _generation++;
        _token = token;
        _masterPin = null;
        _failedPins = 0;
        final userRaw = data['user'];
        if (userRaw is Map) {
          _email = userRaw['email']?.toString() ?? email;
          _name = userRaw['name']?.toString() ?? 'Online Puja Admin';
        }

        if (setPin != null && RegExp(r'^\d{4}) {
          _masterPin = setPin;
        }

        _isAuthenticated = true;
        _isLocked = false;

        try {
          final prefs = await SharedPreferences.getInstance();
          await _secure.write(key: _prefToken, value: _token!);
          await prefs.setString(_prefEmail, _email);
          await prefs.setString(_prefName, _name);
          await prefs.setBool(_prefIsLocked, false);
          if (_masterPin != null) {
            await _secure.write(key: _prefPin, value: _masterPin!);
          } else {
            await _secure.delete(key: _prefPin);
          }
        } catch (storageErr) {
          debugPrint('SharedPreferences save warning: $storageErr');
        }

        notifyListeners();
        return (
          success: true,
          message: data['message']?.toString() ?? 'Authenticated 🙏',
        );
      } else {
        final msg = data['message']?.toString() ??
            data['error']?.toString() ??
            'Authentication failed (HTTP ${res.statusCode})';
        return (success: false, message: msg);
      }
    } catch (e) {
      debugPrint('Manager login exception: $e');
      return (
        success: false,
        message: 'Connection error ($e). Please check your internet connection.',
      );
    }
  }

  /// Unlock with 4-Digit Quick PIN
  bool unlockWithPin(String pin) {
    if (!_isAuthenticated || _failedPins >= 5) return false;
    if (_masterPin != null && _masterPin == pin) {
      _failedPins = 0;
      _isLocked = false;
      SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, false));
      notifyListeners();
      return true;
    }
    _failedPins++;
    if (_failedPins >= 5) logout();
    return false;
  }

  /// Set or update the 4-digit Master Quick PIN
  Future<void> setMasterPin(String pin) async {
    if (!_isAuthenticated || !RegExp(r'^\d{4}
    notifyListeners();
  }

  /// Instant lock command center
  void lockApp() {
    _isLocked = true;
    SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, true));
    notifyListeners();
  }

  /// Refresh the manager JWT token via the backend `/refresh` endpoint.
  Future<bool> refreshToken() async {
    try {
      if (_token == null || _token!.isEmpty) return false;
      final generation = _generation;
      final res = await http.post(
        Uri.parse('${ManagerEnv.apiBase}/refresh'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({'email': _email}),
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['success'] == true) {
          final newToken = decoded['token']?.toString() ?? '';
          if (newToken.isNotEmpty && generation == _generation && _isAuthenticated) {
            _token = newToken;
            await _secure.write(key: _prefToken, value: _token!);
            notifyListeners();
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _isAuthenticated) {
      if (hasPin) {
        lockApp();
      } else {
        logout();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Full executive logout
  Future<void> logout() async {
    final oldToken = _token;
    _generation++;
    _masterPin = null;
    _failedPins = 0;
    _token = null;
    _isAuthenticated = false;
    _isLocked = false;
    notifyListeners();
    await _secure.delete(key: _prefToken);
    await _secure.delete(key: _prefPin);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefToken);
    await prefs.remove(_prefPin);
    await prefs.remove(_prefIsLocked);
    if (oldToken != null) {
      try {
        await http.post(Uri.parse('${ManagerEnv.apiBase}/logout'), headers: {'Authorization': 'Bearer $oldToken', 'Accept': 'application/json'}).timeout(const Duration(seconds: 10));
      } catch (_) { /* Local logout remains effective offline. */ }
    }
  }
}
).hasMatch(setPin)) {
          _masterPin = setPin;
        }

        _isAuthenticated = true;
        _isLocked = false;

        try {
          final prefs = await SharedPreferences.getInstance();
          await _secure.write(key: _prefToken, value: _token!);
          await prefs.setString(_prefEmail, _email);
          await prefs.setString(_prefName, _name);
          await prefs.setBool(_prefIsLocked, false);
          if (_masterPin != null) {
            await prefs.setString(_prefPin, _masterPin!);
          }
        } catch (storageErr) {
          debugPrint('SharedPreferences save warning: $storageErr');
        }

        notifyListeners();
        return (
          success: true,
          message: data['message']?.toString() ?? 'Authenticated 🙏',
        );
      } else {
        final msg = data['message']?.toString() ??
            data['error']?.toString() ??
            'Authentication failed (HTTP ${res.statusCode})';
        return (success: false, message: msg);
      }
    } catch (e) {
      debugPrint('Manager login exception: $e');
      return (
        success: false,
        message: 'Connection error ($e). Please check your internet connection.',
      );
    }
  }

  /// Unlock with 4-Digit Quick PIN
  bool unlockWithPin(String pin) {
    if (_masterPin != null && _masterPin == pin) {
      _isLocked = false;
      SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, false));
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Set or update the 4-digit Master Quick PIN
  Future<void> setMasterPin(String pin) async {
    _masterPin = pin;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefPin, pin);
    notifyListeners();
  }

  /// Instant lock command center
  void lockApp() {
    _isLocked = true;
    SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, true));
    notifyListeners();
  }

  /// Refresh the manager JWT token via the backend `/refresh` endpoint.
  Future<bool> refreshToken() async {
    try {
      if (_token == null || _token!.isEmpty) return false;
      final res = await http.post(
        Uri.parse('https://onlinepuja.live/api/manager/refresh'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({'email': _email}),
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['success'] == true) {
          final newToken = decoded['token']?.toString() ?? '';
          if (newToken.isNotEmpty) {
            _token = newToken;
            final prefs = await SharedPreferences.getInstance();
            await _secure.write(key: _prefToken, value: _token!);
            notifyListeners();
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  /// Full executive logout
  Future<void> logout() async {
    _token = null;
    _isAuthenticated = false;
    _isLocked = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefToken);
    await prefs.remove(_prefIsLocked);
    notifyListeners();
  }
}
).hasMatch(pin)) return;
    await _secure.write(key: _prefPin, value: pin);
    _masterPin = pin;
    notifyListeners();
  }

  /// Instant lock command center
  void lockApp() {
    _isLocked = true;
    SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, true));
    notifyListeners();
  }

  /// Refresh the manager JWT token via the backend `/refresh` endpoint.
  Future<bool> refreshToken() async {
    try {
      if (_token == null || _token!.isEmpty) return false;
      final res = await http.post(
        Uri.parse('https://onlinepuja.live/api/manager/refresh'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({'email': _email}),
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['success'] == true) {
          final newToken = decoded['token']?.toString() ?? '';
          if (newToken.isNotEmpty) {
            _token = newToken;
            final prefs = await SharedPreferences.getInstance();
            await _secure.write(key: _prefToken, value: _token!);
            notifyListeners();
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  /// Full executive logout
  Future<void> logout() async {
    _token = null;
    _isAuthenticated = false;
    _isLocked = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefToken);
    await prefs.remove(_prefIsLocked);
    notifyListeners();
  }
}
).hasMatch(setPin)) {
          _masterPin = setPin;
        }

        _isAuthenticated = true;
        _isLocked = false;

        try {
          final prefs = await SharedPreferences.getInstance();
          await _secure.write(key: _prefToken, value: _token!);
          await prefs.setString(_prefEmail, _email);
          await prefs.setString(_prefName, _name);
          await prefs.setBool(_prefIsLocked, false);
          if (_masterPin != null) {
            await prefs.setString(_prefPin, _masterPin!);
          }
        } catch (storageErr) {
          debugPrint('SharedPreferences save warning: $storageErr');
        }

        notifyListeners();
        return (
          success: true,
          message: data['message']?.toString() ?? 'Authenticated 🙏',
        );
      } else {
        final msg = data['message']?.toString() ??
            data['error']?.toString() ??
            'Authentication failed (HTTP ${res.statusCode})';
        return (success: false, message: msg);
      }
    } catch (e) {
      debugPrint('Manager login exception: $e');
      return (
        success: false,
        message: 'Connection error ($e). Please check your internet connection.',
      );
    }
  }

  /// Unlock with 4-Digit Quick PIN
  bool unlockWithPin(String pin) {
    if (_masterPin != null && _masterPin == pin) {
      _isLocked = false;
      SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, false));
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Set or update the 4-digit Master Quick PIN
  Future<void> setMasterPin(String pin) async {
    _masterPin = pin;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefPin, pin);
    notifyListeners();
  }

  /// Instant lock command center
  void lockApp() {
    _isLocked = true;
    SharedPreferences.getInstance().then((p) => p.setBool(_prefIsLocked, true));
    notifyListeners();
  }

  /// Refresh the manager JWT token via the backend `/refresh` endpoint.
  Future<bool> refreshToken() async {
    try {
      if (_token == null || _token!.isEmpty) return false;
      final res = await http.post(
        Uri.parse('https://onlinepuja.live/api/manager/refresh'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({'email': _email}),
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['success'] == true) {
          final newToken = decoded['token']?.toString() ?? '';
          if (newToken.isNotEmpty) {
            _token = newToken;
            final prefs = await SharedPreferences.getInstance();
            await _secure.write(key: _prefToken, value: _token!);
            notifyListeners();
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  /// Full executive logout
  Future<void> logout() async {
    _token = null;
    _isAuthenticated = false;
    _isLocked = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefToken);
    await prefs.remove(_prefIsLocked);
    notifyListeners();
  }
}
