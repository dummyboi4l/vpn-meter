import Foundation
import CryptoKit

// Offline key. Only the public verification key belongs in Git.
let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VPN Meter Release")
let keyFile = dir.appendingPathComponent("release.key")
let publicFile = URL(fileURLWithPath:"updates/public.txt")
let args = CommandLine.arguments
if args.count == 2 && args[1] == "init" {
    guard !FileManager.default.fileExists(atPath:keyFile.path), !FileManager.default.fileExists(atPath:publicFile.path) else { fatalError("Existing key. Refusing to rotate it.") }
    try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath:keyFile.path, contents:key.rawRepresentation,attributes:[.posixPermissions:0o600]) else { fatalError("Key creation failed") }
    try key.publicKey.rawRepresentation.base64EncodedData().write(to:publicFile,options:.withoutOverwriting)
} else {
    guard args.count == 3 else { fatalError("swift tools/sign.swift VERSION RELEASE_DIRECTORY") }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation:Data(contentsOf:keyFile))
    guard try Data(contentsOf:publicFile) == key.publicKey.rawRepresentation.base64EncodedData() else { fatalError("Key mismatch") }
    let release = URL(fileURLWithPath:args[2],isDirectory:true)
    var records = [String:[String:String]]()
    for (platform,file) in [("windows-x64","VPN-Meter-Windows-x64.exe"),("macos-arm64","VPN-Meter-macOS-arm64.zip")] {
        let url = release.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath:url.path) { continue }
        let bytes = try Data(contentsOf:url)
        let digest = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let message = ["VPNMeter-v1",platform,args[1],String(bytes.count),digest].joined(separator:"\n")
        let sig = try key.signature(for:Data(message.utf8))
        records[platform] = ["version":args[1],"size":String(bytes.count),"sha256":digest,"signature":sig.base64EncodedString()]
    }
    guard !records.isEmpty else {fatalError("No release assets")}
    try JSONSerialization.data(withJSONObject:records,options:[.prettyPrinted,.sortedKeys]).write(to:release.appendingPathComponent("updates.json"))
}
