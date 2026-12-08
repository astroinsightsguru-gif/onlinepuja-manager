/// CallKit full-screen incoming call overlay for locked-screen support.
///
/// Works on iOS (CallKit) and Android (foreground service + full-screen intent).
/// Call `showIncomingCall` when a push notification / socket event signals
/// an incoming audio/video consultation.
library op_shared.callkit;

import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

/// Data required to display an incoming call screen.
class IncomingCallData {
  IncomingCallData({
    required this.id,
    required this.callerName,
    required this.callerImage,
    required this.handle,
    required this.type, // 'audio' or 'video'
    required this.callKitHandleType, // 'number' or 'generic'
    this.duration = 0,
    this.extra = const {},
  });

  /// Unique call identifier (used by CallKit to dismiss the screen).
  final String id;

  /// Name shown on the incoming call screen.
  final String callerName;

  /// Optional avatar URL.
  final String callerImage;

  /// Phone number / handle shown to the OS.
  final String handle;

  /// 'audio' or 'video'.
  final String type;

  /// CallKit handle type: 'number' (shows as phone number) or 'generic' (shows as name).
  final String callKitHandleType;

  /// Duration in seconds (optional).
  final int duration;

  /// Extra payload forwarded to the app when the call is answered / ended.
  final Map<String, dynamic> extra;
}

/// Result returned after the user interacts with the incoming call screen.
class CallKitResult {
  const CallKitResult({required this.action, this.callId, this.extra});

  /// 'accept', 'decline', 'end', or 'timeout'.
  final String action;

  /// CallKit call ID (if applicable).
  final String? callId;

  /// Extra payload from the call data.
  final Map<String, dynamic>? extra;
}

/// Thin wrapper around `flutter_callkit_incoming`.
class CallKitService {
  CallKitService._();
  static final CallKitService instance = CallKitService._();

  /// iOS: Configure the CallKit provider once on app startup.
  Future<void> setup() async {
    await FlutterCallkitIncoming.setup(
      appName: 'OnlinePuja',
      ringtonePath: 'system_ringtone',
      backgroundColor: '#FF6B35',
      incomingCallNotificationCategory: 'INCOMING_CALL',
    );
  }

  /// Show a full-screen incoming call overlay (works even when phone is locked).
  ///
  /// Returns a [CallKitResult] stream via the `onEvent` callback on
  /// `FlutterCallkitIncoming`. Callers should listen to `onEvent` separately.
  Future<void> showIncomingCall(IncomingCallData data) async {
    final params = CallKitIncomingParams(
      id: data.id,
      nameCaller: data.callerName,
      handle: data.handle,
      type: data.type == 'video' ? CallKitType.video : CallKitType.audio,
      handleType: data.callKitHandleType == 'number'
          ? CallKitHandleType.number
          : CallKitHandleType.generic,
      textAccept: 'Accept',
      textDecline: 'Decline',
      missedCallNotification: const CallKitMissedCallNotification(
        show: true,
        subtitle: 'Missed call',
      ),
      extra: data.extra,
      duration: data.duration < 1 ? 30 : data.duration,
      headers: <String, dynamic>{},
      image: data.callerImage.isNotEmpty ? data.callerImage : null,
    );

    await FlutterCallkitIncoming.showCallkitIncoming(params);
  }

  /// End / dismiss the active incoming call screen.
  Future<void> endCall({String? callId}) async {
    await FlutterCallkitIncoming.endCall(callId: callId ?? '');
  }

  /// Report that the call was answered (dismisses incoming screen, call continues).
  Future<void> reportConnected({String? callId}) async {
    await FlutterCallkitIncoming.reportCallConnected(callId: callId ?? '');
  }

  /// Report that the call ended.
  Future<void> reportEnded({String? callId}) async {
    await FlutterCallkitIncoming.endCall(callId: callId ?? '');
  }
}
