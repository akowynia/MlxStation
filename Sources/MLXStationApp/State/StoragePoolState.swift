import Foundation
import Observation
import MLXCore

@Observable
public final class StoragePoolState: @unchecked Sendable {
    public var volumes: [StorageVolume] = []
    public var disconnectedVolumeIds: Set<UUID> = []
    public var defaultVolumeId: UUID?
    public var warningBannerMessage: String?

    public init(volumes: [StorageVolume] = []) {
        self.volumes = volumes
        self.defaultVolumeId = volumes.first(where: { $0.isDefault })?.id ?? volumes.first?.id
    }

    public func updateVolumes(_ newVolumes: [StorageVolume]) {
        self.volumes = newVolumes
        self.defaultVolumeId = newVolumes.first(where: { $0.isDefault })?.id ?? newVolumes.first?.id
        recheckAvailability()
    }

    public func recheckAvailability() {
        var disconnected = Set<UUID>()
        let fileManager = FileManager.default

        for volume in volumes {
            var isDir: ObjCBool = false
            let exists = fileManager.fileExists(atPath: volume.path.path, isDirectory: &isDir)
            if !exists || !isDir.boolValue || !volume.isAvailable {
                disconnected.insert(volume.id)
            }
        }

        self.disconnectedVolumeIds = disconnected

        if !disconnected.isEmpty {
            self.warningBannerMessage = "One or more external NVMe storage volumes are disconnected. Associated models are unavailable."
        } else {
            self.warningBannerMessage = nil
        }
    }

    public func isVolumeAvailable(id: UUID) -> Bool {
        guard let volume = volumes.first(where: { $0.id == id }) else { return false }
        return volume.isAvailable && !disconnectedVolumeIds.contains(id)
    }

    public var defaultVolume: StorageVolume? {
        if let id = defaultVolumeId {
            return volumes.first(where: { $0.id == id })
        }
        return volumes.first(where: { $0.isDefault }) ?? volumes.first
    }
}
