import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 身份加密工具：Ed25519 签名/验签、公钥指纹、认证握手 transcript。
///
/// 设计：deviceId = 公钥指纹（SHA-256 前 16 字节 hex），
/// 握手时双方用长期私钥对 transcript 签名互验，防止冒充与中间人。
final _ed25519 = Ed25519();

/// 公钥指纹：SHA-256 取前 16 字节，hex 编码（32 字符），即 deviceId
Future<String> identityFingerprint(List<int> publicKeyBytes) async {
  final digest = await Sha256().hash(publicKeyBytes);
  return bytesToHex(digest.bytes.sublist(0, 16));
}

String bytesToHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// 认证签名内容：绑定协议版本、双方公钥与双方随机数，
/// 防重放、防把签名转发到别的会话/别的设备。
/// A 固定为 TCP 发起方，双方按同一角色顺序拼接。
List<int> buildAuthTranscript({
  required List<int> publicKeyA,
  required List<int> publicKeyB,
  required List<int> nonceA,
  required List<int> nonceB,
}) {
  final builder = BytesBuilder();
  builder.add(utf8.encode('wflanchat-auth-v1'));
  builder.add(publicKeyA);
  builder.add(publicKeyB);
  builder.add(nonceA);
  builder.add(nonceB);
  return builder.toBytes();
}

/// 用本机长期私钥签名
Future<List<int>> identitySign(SimpleKeyPair keyPair, List<int> message) async {
  final signature = await _ed25519.sign(message, keyPair: keyPair);
  return signature.bytes;
}

/// 用对方公钥验签
Future<bool> identityVerify(
  List<int> publicKeyBytes,
  List<int> message,
  List<int> signatureBytes,
) async {
  try {
    return await _ed25519.verify(
      message,
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(publicKeyBytes, type: KeyPairType.ed25519),
      ),
    );
  } catch (_) {
    return false;
  }
}
