import Foundation

// Puts a release in the place of the app before it, on a Mac, with the code the app does it with. For ipad.yml:
//   try-update <Applications/OwlLuna.app> <folder with update.json and MathNotes.aar>

extension NSError {
    /// The app's own is in StorageRoot.swift, with more than this needs.
    var isOutOfSpace: Bool { false }
}

let live = URL(filePath: CommandLine.arguments[1]), made = URL(filePath: CommandLine.arguments[2])
guard let slot = UpdateSlot(live: live), let installed = UpdateSlot.build(of: live) else { fatalError("Not laid out as in LiveContainer") }
let release = try JSONDecoder().decode(UpdateRelease.self, from: Data(contentsOf: made.appending(path: "update.json")))
let archive = made.appending(path: "MathNotes.aar")
do {
    if let refusal = slot.refusal() { throw refusal }
    try slot.prepare(archive, as: release, over: installed, system: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))
    try slot.install()
} catch {
    print("::error::\(error.localizedDescription)")
    exit(1)
}
guard UpdateSlot.build(of: live) == release.build, UpdateSlot.build(of: slot.previous) == installed else { fatalError("The builds didn't change places") }
guard let version = release.version, UpdateSlot.version(of: live) == version else { fatalError("update.json and the app differ on the version") }
guard try Data(contentsOf: archive).count == release.size else { fatalError("update.json has the wrong size") }
print("Build \(installed) became build \(release.build), version \(version).")
