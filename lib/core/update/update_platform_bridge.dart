import 'dart:io';

import 'package:flutter/services.dart';

import 'app_update_service.dart';

enum AndroidInstallResult { launched, permissionRequired }

class UpdatePlatformBridge {
  const UpdatePlatformBridge();

  static const _channel = MethodChannel('ae.aveonex.filarithm/update');

  Future<UpdateTarget> target() async {
    if (Platform.isAndroid) {
      final abis =
          await _channel.invokeListMethod<String>('supportedAbis') ?? const [];
      if (abis.contains('arm64-v8a')) return UpdateTarget.androidArm64;
      if (abis.contains('armeabi-v7a')) return UpdateTarget.androidArmV7;
      return UpdateTarget.unsupported;
    }
    if (Platform.isLinux) {
      final osRelease = await File('/etc/os-release').readAsString();
      final version = RegExp(
        r'^VERSION_ID="?([^"\r\n]+)"?',
        multiLine: true,
      ).firstMatch(osRelease)?.group(1);
      return linuxTargetForVersion(version);
    }
    if (Platform.isWindows) return UpdateTarget.windows;
    return UpdateTarget.unsupported;
  }

  /// Maps Ubuntu point releases to the nearest supported LTS package line.
  ///
  /// Ubuntu desktop upgrades such as 24.10 keep the same ABI family as the
  /// 24.04 package, so exact VERSION_ID matching would incorrectly disable
  /// updates on otherwise supported installations.
  static UpdateTarget linuxTargetForVersion(String? version) {
    final normalized = version?.trim() ?? '';
    if (normalized.startsWith('22.')) return UpdateTarget.ubuntu2204;
    if (normalized.startsWith('24.')) return UpdateTarget.ubuntu2404;
    if (normalized.startsWith('26.')) return UpdateTarget.ubuntu2604;
    return UpdateTarget.unsupported;
  }

  Future<AndroidInstallResult> installAndroidApk(String path) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('APK installation is only available on Android.');
    }
    final allowed =
        await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    if (!allowed) {
      await _channel.invokeMethod<void>('openInstallPermission');
      return AndroidInstallResult.permissionRequired;
    }
    await _channel.invokeMethod<void>('installApk', {'filePath': path});
    return AndroidInstallResult.launched;
  }
}
