import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/services/identity_crypto.dart';

void main() {
  test('公钥指纹稳定且 deviceId 与公钥绑定', () async {
    final keyPair = await Ed25519().newKeyPair();
    final publicKey = (await keyPair.extractPublicKey()).bytes;

    final fp1 = await identityFingerprint(publicKey);
    final fp2 = await identityFingerprint(publicKey);
    expect(fp1, fp2);
    expect(fp1.length, 32); // 16 字节 hex = 32 字符

    // 另一把公钥的指纹必须不同（冒充者无法构造同 deviceId）
    final other = await Ed25519().newKeyPair();
    final otherFp = await identityFingerprint((await other.extractPublicKey()).bytes);
    expect(otherFp, isNot(fp1));
  });

  test('私钥导出/导入后公钥不变（重装前身份可持续）', () async {
    final keyPair = await Ed25519().newKeyPair();
    final seed = await keyPair.extractPrivateKeyBytes();
    final restored = await Ed25519().newKeyPairFromSeed(seed);

    final pub1 = (await keyPair.extractPublicKey()).bytes;
    final pub2 = (await restored.extractPublicKey()).bytes;
    expect(pub2, pub1);
  });

  test('transcript 签名/验签：正确公钥通过，错误公钥或篡改内容失败', () async {
    final a = await Ed25519().newKeyPair();
    final b = await Ed25519().newKeyPair();
    final pubA = (await a.extractPublicKey()).bytes;
    final pubB = (await b.extractPublicKey()).bytes;

    final transcript = buildAuthTranscript(
      publicKeyA: pubA,
      publicKeyB: pubB,
      nonceA: List<int>.filled(32, 1),
      nonceB: List<int>.filled(32, 2),
    );

    final sigB = await identitySign(b, transcript);
    expect(await identityVerify(pubB, transcript, sigB), isTrue);
    // 用错的公钥验签必须失败（冒充者没有对应私钥）
    expect(await identityVerify(pubA, transcript, sigB), isFalse);

    // 篡改 transcript（如替换 nonce 重放）验签必须失败
    final tampered = buildAuthTranscript(
      publicKeyA: pubA,
      publicKeyB: pubB,
      nonceA: List<int>.filled(32, 9),
      nonceB: List<int>.filled(32, 2),
    );
    expect(await identityVerify(pubB, tampered, sigB), isFalse);
  });
}
