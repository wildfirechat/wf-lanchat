import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:device_info_plus_ohos/device_info_plus_ohos.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/service_strings.dart';

import '../models/my_device_info.dart';
import 'identity_crypto.dart';

/// 设备信息服务
///
/// 负责生成、读取和管理本设备的 deviceId 与 displayName。
/// deviceId = 本机 Ed25519 公钥指纹。
/// 私钥以文件形式存于应用支持目录（macOS ~/Library/Application Support/
/// cn.wildfirechat.lanchat/identity.key），删除该目录即重置为全新身份。
class DeviceInfoService {
  /// 旧版存放私钥的 SharedPreferences key（仅用于迁移，迁移后删除）
  static const _privateKeyKey = 'wflanchat_identity_private_key_v1';
  static const _displayNameKey = 'wflanchat_display_name';
  static const _createdAtKey = 'wflanchat_created_at';
  static const _avatarVersionKey = 'wflanchat_avatar_version';
  static const _identityFileName = 'identity.key';

  final DeviceInfoPlugin _deviceInfoPlugin = DeviceInfoPlugin();

  SimpleKeyPair? _keyPair;

  /// 身份密钥对（Ed25519），首次调用生成并以文件持久化
  Future<SimpleKeyPair> getIdentityKeyPair() async {
    final existing = _keyPair;
    if (existing != null) return existing;

    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, _identityFileName));

    String? b64;
    if (await file.exists()) {
      b64 = (await file.readAsString()).trim();
    } else {
      // 旧版私钥存在 SharedPreferences 的，迁移到文件后删除
      final prefs = await SharedPreferences.getInstance();
      b64 = prefs.getString(_privateKeyKey);
      if (b64 != null) {
        await file.writeAsString(b64);
        await prefs.remove(_privateKeyKey);
      }
    }

    if (b64 != null && b64.isNotEmpty) {
      _keyPair = await Ed25519().newKeyPairFromSeed(base64Decode(b64));
    } else {
      _keyPair = await Ed25519().newKeyPair();
      await file.writeAsString(
        base64Encode(await _keyPair!.extractPrivateKeyBytes()),
      );
    }
    return _keyPair!;
  }

  /// 本机长期公钥（32 字节）
  Future<List<int>> getPublicKeyBytes() async {
    final keyPair = await getIdentityKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    return publicKey.bytes;
  }

  /// 本机 deviceId（公钥指纹，32 位 hex）
  Future<String> getIdentityDeviceId() async =>
      identityFingerprint(await getPublicKeyBytes());

  /// 用本机长期私钥签名（认证握手用）
  Future<List<int>> sign(List<int> message) async =>
      identitySign(await getIdentityKeyPair(), message);

  /// 获取本设备信息，首次调用时会生成身份密钥对与 deviceId
  Future<MyDeviceInfo> getMyDeviceInfo() async {
    final prefs = await SharedPreferences.getInstance();

    final deviceId = await getIdentityDeviceId();
    var createdAtMillis = prefs.getInt(_createdAtKey);
    if (createdAtMillis == null) {
      createdAtMillis = DateTime.now().millisecondsSinceEpoch;
      await prefs.setInt(_createdAtKey, createdAtMillis);
    }

    // 设备名取自本机系统信息（型号/计算机名），不可修改；
    // 昵称（displayName）由用户设置，为空时回退用设备名展示。
    final deviceName = await _getLocalDeviceName() ?? trService('unknown');
    var displayName = prefs.getString(_displayNameKey);
    displayName ??= deviceName;

    return MyDeviceInfo(
      deviceId: deviceId,
      displayName: displayName,
      deviceName: deviceName,
      platform: await _getPlatformDescription(),
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMillis),
      avatarVersion: prefs.getInt(_avatarVersionKey) ?? 0,
    );
  }

  /// 设置用户自定义展示名
  Future<void> setDisplayName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_displayNameKey, name.trim());
  }

  /// 是否已显式设置过昵称（未设置时 displayName 回退为设备名）
  Future<bool> hasCustomDisplayName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_displayNameKey)?.isNotEmpty == true;
  }

  /// 本机头像版本号
  Future<int> getAvatarVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_avatarVersionKey) ?? 0;
  }

  /// 持久化本机头像版本号（设置/清空头像时 +1 后写入）
  Future<void> setAvatarVersion(int version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_avatarVersionKey, version);
  }

  /// 本机设备名：设备型号/计算机名，取不到时返回 null
  Future<String?> _getLocalDeviceName() async {
    try {
      if (Platform.isAndroid) {
        final info = await _deviceInfoPlugin.androidInfo;
        return info.model;
      } else if (Platform.isIOS) {
        final info = await _deviceInfoPlugin.iosInfo;
        return info.model;
      } else if (Platform.isMacOS) {
        final info = await _deviceInfoPlugin.macOsInfo;
        return info.computerName;
      } else if (Platform.isWindows) {
        final info = await _deviceInfoPlugin.windowsInfo;
        return info.computerName;
      } else if (Platform.isLinux) {
        final info = await _deviceInfoPlugin.linuxInfo;
        return info.prettyName;
      } else if (Platform.operatingSystem == 'ohos') {
        // HarmonyOS NEXT：marketName 为市场名（如 "Mate 60"），取不到回退型号
        final info = await DeviceInfoOhosPlugin().ohosDeviceInfo;
        return info.marketName.isNotEmpty ? info.marketName : info.productModel;
      }
    } catch (e) {
      // 忽略获取失败，fallback 到 "用户"
    }
    return null;
  }

  /// 平台与系统版本描述，随广播包发给对端展示，
  /// 如 "macOS 14.5.0" / "Android 14 (SDK 34)" / "iOS 17.2"。
  Future<String> _getPlatformDescription() async {
    try {
      if (Platform.isAndroid) {
        final info = await _deviceInfoPlugin.androidInfo;
        return 'Android ${info.version.release} (SDK ${info.version.sdkInt})';
      } else if (Platform.isIOS) {
        final info = await _deviceInfoPlugin.iosInfo;
        return 'iOS ${info.systemVersion}';
      } else if (Platform.isMacOS) {
        final info = await _deviceInfoPlugin.macOsInfo;
        return 'macOS ${info.majorVersion}.${info.minorVersion}.${info.patchVersion}';
      } else if (Platform.isWindows) {
        final info = await _deviceInfoPlugin.windowsInfo;
        return 'Windows ${info.majorVersion}.${info.minorVersion} (Build ${info.buildNumber})';
      } else if (Platform.isLinux) {
        final info = await _deviceInfoPlugin.linuxInfo;
        return info.prettyName.isNotEmpty ? info.prettyName : 'Linux';
      } else if (Platform.operatingSystem == 'ohos') {
        final info = await DeviceInfoOhosPlugin().ohosDeviceInfo;
        return info.displayVersion.isNotEmpty
            ? 'HarmonyOS ${info.displayVersion}'
            : 'HarmonyOS';
      }
    } catch (e) {
      // 获取失败时退回裸操作系统名
    }
    // HarmonyOS NEXT 在鸿蒙 fork 上 operatingSystem 为 'ohos'
    return Platform.operatingSystem == 'ohos' ? 'HarmonyOS' : Platform.operatingSystem;
  }
}
