-- adapters/daemonic/loader_keys.lua -- the two PUBLIC keys a Daemonic loader
-- trusts when it replaces itself (aa/systems/loader_update.lua, daemonic branch).
--
-- The SAME pair the NilName bootstrap stub pins (adapters/nilname/bootstrap/
-- _aa_boot.lua, built by tools/build_bootstrap.py from tools/keys/*.pub.pem),
-- in the exact literal form `tools/loader_signing.py pubkey-lua` prints. Public
-- halves only: nothing here is secret. The private keys never enter the repo.
--
-- [1] = primary (what tools/publish_loader.py signs with day to day)
-- [2] = backup  (kept OFFLINE; compromise recovery). The first loader that
--       verifies under the backup and not the primary revokes the primary on
--       that machine for good -- the same one-way rule the stub keeps.
--
-- tools/bundle_loader.py bakes this file into the Daemonic one-file loader (a
-- preload sibling, like aes.lua) and REFUSES to build when tools/keys/ holds
-- public keys that differ from these; tools/test_bundle_loader_daemonic.py pins
-- it too. Rotate by regenerating with pubkey-lua, never by hand-editing hex.
return {
    { alg = "rsa-pkcs1v15-sha256", e = 65537, n = "b08b225b8418d4a566f292ff7e821ba14657d954a9567e19168275e979de1a51ac09f1fa479623c49674d553b51d391ea8562b7915c5d1e785122de38d2498a1a351b89f0c8bb653f5efaf0b87f9f56318b333386b260e56d77b75568b61ce8d5df4106cbb67529ada167dcf059575311d3705839cfea593ba730f5c583dc0520c7dee3555e6a03921bd19ad81929a27cb2bd0f1ed09911aa6fb413d17c4eb0846828a4354b6cfe8fc9f51a5d20a6145f094cbb3bcd38adad5c62e6691bb86f850a2ea6ec3943358994ccb6dbf743907629d8927c9901362619717cfc1653e9c3f282eb2d71c4b482ddcabcc052fb034bb8d0cd638abb21d60cbf0fb12068373" },
    { alg = "rsa-pkcs1v15-sha256", e = 65537, n = "d1563f3710ec8b67705d492acce02b01868510d01e28fc325770586375cd460eeb6b90ca476b9f32556a374883ec74dc1de7fead6b1763d70c6125c6f8c4380ec714ae4d606814528d6d51e0fe1d758c74b3d55e74728860c378152ce92de58f9536af28802703d702b9d460f2f56b282704820f7fa984c2b2984ecc48f3e3b1ed64e94f95355b68ab01a502f54f8e18bfe5d025dc36ce9719b44e8491963bcb2e249cef0d55e07e57745e0ce7ed0ce31f340da3fc95f7b9e240693a572f7a02f22fc6eea7230aa31a4f639d94ea33b3bf0082d23b94e11c55ba0ae651a4ab64546bcb90ff49bb8ff6c00856cf43e1109b90c9f4787970ef58d440811a24890b" },
}
