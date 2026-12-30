import SwiftUI
import UniformTypeIdentifiers
import RoomScanCore

struct PhotogrammetryStudioView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let homeID: UUID

    @State private var importingModel = false
    @State private var importingOrtho = false
    @State private var pendingModel: (name: String, data: Data)?
    @State private var errorMessage: String?
    @State private var sourcePoints: [Vec3] = []
    @State private var targetPoints: [Vec3] = []
    @State private var showAlignView = false

    private var home: Home? { store.home(id: homeID) }
    private var site: PhotogrammetrySite? { home.flatMap { store.photogrammetrySite(in: $0) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Import GLB, OBJ, PLY, or a zip") { importingModel = true }
                    Button("Import an orthophoto GeoTIFF") { importingOrtho = true }
                    if let site {
                        Text("\(site.sourceName) · \(site.triangleCount) triangles · \(site.vertexCount) vertices")
                            .foregroundStyle(Theme.secondary)
                        Text(site.summary)
                            .font(.footnote)
                            .foregroundStyle(Theme.secondary)
                        Text(String(format: "Alignment error %.1f cm", site.errorCentimeters))
                        Button("Export this photogrammetry model") { exportModel() }
                    }
                } header: {
                    Text("Import")
                } footer: {
                    Text("The mesh stays in this home's folder on the phone. It is left out of the share zip, the layout JSON, and the Home Assistant upload unless you turn on the Settings option. Gaussian splat files open as a coloured point cloud.")
                }

                if site != nil {
                    alignSection
                    fineTuneSection
                    Section {
                        Button("Remove the photogrammetry model", role: .destructive) {
                            store.removePhotogrammetry(homeId: homeID)
                        }
                    }
                }
            }
            .navigationTitle("Photogrammetry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $importingModel,
                allowedContentTypes: modelTypes,
                allowsMultipleSelection: false
            ) { result in
                importModel(result)
            }
            .fileImporter(
                isPresented: $importingOrtho,
                allowedContentTypes: orthoTypes,
                allowsMultipleSelection: false
            ) { result in
                importOrtho(result)
            }
            .sheet(isPresented: $showAlignView) {
                if let home {
                    PhotogrammetryPickView(
                        home: home,
                        mesh: store.photogrammetryMesh(in: home),
                        transform: site?.transform.similarity ?? .identity,
                        sourcePoints: $sourcePoints,
                        targetPoints: $targetPoints
                    )
                }
            }
            .alert("Couldn't import the model", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    @ViewBuilder
    private var alignSection: some View {
        Section {
            Button("Auto-align") { autoAlign() }
            Button("Pick 3 matching points") {
                sourcePoints = []
                targetPoints = []
                showAlignView = true
            }
            Button("Apply the 3-point alignment") { applyThreePoint() }
                .disabled(sourcePoints.count < 3 || targetPoints.count < 3)
            if let site {
                Text("Last method: \(site.method.rawValue). Error \(String(format: "%.1f", site.errorCentimeters)) cm.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }
        } header: {
            Text("Align with the exterior and rooms")
        } footer: {
            Text("Auto-align uses GPS when the model or orthophoto is georeferenced, otherwise ICP against the outdoor LiDAR mesh, then a ground-plane and indoor-outline fit. Three matching points solve scale, yaw, and position.")
        }
    }

    @ViewBuilder
    private var fineTuneSection: some View {
        Section {
            HStack {
                Button("Left") { nudge(dx: -0.1) }
                Button("Right") { nudge(dx: 0.1) }
                Button("Forward") { nudge(dz: 0.1) }
                Button("Back") { nudge(dz: -0.1) }
            }
            HStack {
                Button("Rotate left") { nudge(yaw: -0.04) }
                Button("Rotate right") { nudge(yaw: 0.04) }
                Button("Raise") { nudge(dy: 0.05) }
                Button("Lower") { nudge(dy: -0.05) }
            }
            HStack {
                Button("Larger") { nudge(scale: 1.02) }
                Button("Smaller") { nudge(scale: 0.98) }
            }
        } header: {
            Text("Fine-tune")
        }
    }

    private var modelTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        for ext in ["glb", "gltf", "obj", "ply", "splat", "zip"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }

    private var orthoTypes: [UTType] {
        var types: [UTType] = [.tiff]
        if let type = UTType(filenameExtension: "tif") { types.append(type) }
        return types
    }

    private func importModel(_ result: Result<[URL], Error>) {
        do {
            let url = try result.get().first
            guard let url else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            pendingModel = (url.lastPathComponent, data)
            try commitImport(orthoName: nil, orthoData: nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importOrtho(_ result: Result<[URL], Error>) {
        do {
            let url = try result.get().first
            guard let url else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            if pendingModel == nil, let home, let site = store.photogrammetrySite(in: home),
               let original = store.mediaData(homeId: homeID, relative: "photogrammetry/original/\(site.sourceName)") {
                pendingModel = (site.sourceName, original)
            }
            try commitImport(orthoName: url.lastPathComponent, orthoData: data)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitImport(orthoName: String?, orthoData: Data?) throws {
        guard let pendingModel else {
            throw PhotogrammetryImportError.malformed("Import the mesh first, then the orthophoto.")
        }
        _ = try store.importPhotogrammetry(
            homeId: homeID,
            request: PhotogrammetryImportRequest(
                modelName: pendingModel.name,
                modelData: pendingModel.data,
                orthophotoName: orthoName,
                orthophotoData: orthoData
            )
        )
    }

    private func exportModel() {
        guard let home, let mesh = store.photogrammetryMesh(in: home), let site = store.photogrammetrySite(in: home) else { return }
        let data = PhotogrammetryExport.glb(mesh: mesh, transform: site.transform.similarity)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("photogrammetry.glb")
        do {
            try data.write(to: url, options: .atomic)
            SharePresenter.present(url: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func autoAlign() {
        guard let home, var site = store.photogrammetrySite(in: home), let mesh = store.photogrammetryMesh(in: home) else { return }
        let exterior = store.exteriorMesh(in: home).map { mesh in
            home.exterior.map { mesh.transformed(by: $0.rigid) } ?? mesh
        }
        let guess = PhotogrammetryAlign.auto(
            mesh: mesh,
            exterior: exterior,
            indoorFootprint: ExteriorAlign.indoorFootprint(for: home),
            georeference: site.georeference,
            homeOrigin: store.homeOrigin(home)
        )
        site.transform = SimilarityYawRecord(guess.transform)
        site.method = guess.method
        site.errorMeters = guess.errorMeters
        site.summary = guess.summary
        try? store.savePhotogrammetry(site, homeId: homeID)
    }

    private func applyThreePoint() {
        guard var site = site, let result = PhotogrammetryAlign.threePoint(source: sourcePoints, target: targetPoints) else { return }
        site.transform = SimilarityYawRecord(result.transform)
        site.method = .threePoint
        site.errorMeters = result.errorMeters
        site.summary = result.summary
        try? store.savePhotogrammetry(site, homeId: homeID)
    }

    private func nudge(dx: Double = 0, dy: Double = 0, dz: Double = 0, yaw: Double = 0, scale: Double = 1) {
        guard var site = site, let home, let mesh = store.photogrammetryMesh(in: home) else { return }
        let next = site.transform.similarity.nudged(dx: dx, dy: dy, dz: dz, yawDelta: yaw, scaleFactor: scale)
        site.transform = SimilarityYawRecord(next)
        site.method = .manual
        if let exterior = store.exteriorMesh(in: home) {
            let target = home.exterior.map { exterior.transformed(by: $0.rigid).vertices } ?? exterior.vertices
            site.errorMeters = PhotogrammetryAlign.errorMeters(mesh: mesh, transform: next, target: target)
        }
        try? store.savePhotogrammetry(site, homeId: homeID)
    }
}

private struct PhotogrammetryPickView: View {
    @Environment(\.dismiss) private var dismiss
    let home: Home
    let mesh: PhotogrammetryMesh?
    let transform: SimilarityYaw
    @Binding var sourcePoints: [Vec3]
    @Binding var targetPoints: [Vec3]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tap 3 points on the drone model, then 3 matching points on the house. Order matters.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                Text("Drone points: \(sourcePoints.count)/3. House points: \(targetPoints.count)/3.")
                PhotogrammetryPickScene(
                    home: home,
                    mesh: mesh,
                    transform: transform,
                    pickingSource: sourcePoints.count < 3,
                    onPick: { point, onSource in
                        if onSource, sourcePoints.count < 3 {
                            sourcePoints.append(transform.inverseApplying(point))
                        } else if !onSource, targetPoints.count < 3 {
                            targetPoints.append(point)
                        }
                    }
                )
            }
            .padding()
            .navigationTitle("Match 3 points")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
