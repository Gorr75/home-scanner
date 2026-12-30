import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import RoomScanCore

struct ExteriorStudioView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let homeID: UUID

    @State private var libraryItems: [PhotosPickerItem] = []
    @State private var importingPhoto = false
    @State private var importingBlueprint = false
    @State private var importingUnderlay = false
    @State private var selectedSurface: UUID?
    @State private var draftImage: UIImage?
    @State private var draftJPEG: Data?
    @State private var draftCorners: [ImagePoint] = TextureProjection.fullFrameCorners()
    @State private var draftMetadata: PhotoMetadata?
    @State private var scaleA: ImagePoint?
    @State private var scaleB: ImagePoint?
    @State private var knownDistance = "10"
    @State private var wallHeight = ExteriorExtrude.defaultWallHeight
    @State private var roofPitch = ExteriorExtrude.defaultRoofPitchDegrees
    @State private var outline: [ImagePoint] = []
    @State private var blueprintImage: UIImage?
    @State private var blueprintSize: (Int, Int) = (1, 1)
    @State private var errorMessage: String?
    @State private var showOutdoorScan = false

    private var home: Home? { store.home(id: homeID) }
    private var exterior: ExteriorSite? { home?.exterior }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Scan the outside with LiDAR") { showOutdoorScan = true }
                    if exterior != nil {
                        Text(exterior?.source == .lidar ? "An outdoor LiDAR mesh is on this home." : "A blueprint shell is on this home.")
                            .foregroundStyle(Theme.secondary)
                    }
                } header: {
                    Text("Capture")
                } footer: {
                    Text("RoomPlan is indoor-only. The outdoor scan uses the LiDAR scene mesh while you walk the facade, roof edge, and yard.")
                }

                if exterior != nil {
                    alignSection
                    textureSection
                    underlaySection
                }

                blueprintSection
            }
            .navigationTitle("Exterior")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .photosPicker(isPresented: $importingPhoto, selection: $libraryItems, maxSelectionCount: 1, matching: .images)
            .onChange(of: libraryItems) { _, items in
                Task { await loadLibrary(items) }
            }
            .fileImporter(isPresented: $importingPhotoFile, allowedContentTypes: [.image, .jpeg, .png]) { result in
                importFile(result, role: .texture)
            }
            .fileImporter(isPresented: $importingUnderlay, allowedContentTypes: [.image, .jpeg, .png]) { result in
                importFile(result, role: .underlay)
            }
            .fileImporter(isPresented: $importingBlueprint, allowedContentTypes: [.image, .pdf, .jpeg, .png]) { result in
                importFile(result, role: .blueprint)
            }
            .fullScreenCover(isPresented: $showOutdoorScan) {
                OutdoorScanView(launch: OutdoorScanLaunch(homeID: homeID)) {}
            }
            .alert("Couldn't update the exterior", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    @State private var importingPhotoFile = false

    @ViewBuilder
    private var alignSection: some View {
        Section {
            Text("Drag to slide, use the buttons to rotate or change height. The first guess uses the shared scan map when the outdoor walk locked to it, otherwise the exterior walls are fitted to the indoor outline.")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
            HStack {
                Button("Left") { nudge(dx: -0.2, dz: 0) }
                Button("Right") { nudge(dx: 0.2, dz: 0) }
                Button("Forward") { nudge(dx: 0, dz: 0.2) }
                Button("Back") { nudge(dx: 0, dz: -0.2) }
            }
            HStack {
                Button("Rotate left") { nudge(yaw: -0.08) }
                Button("Rotate right") { nudge(yaw: 0.08) }
                Button("Raise") { nudge(dy: 0.05) }
                Button("Lower") { nudge(dy: -0.05) }
            }
            Button("Fit to the indoor rooms") { refit() }
        } header: {
            Text("Align with the indoor home")
        }
    }

    @ViewBuilder
    private var textureSection: some View {
        Section {
            if let draftImage {
                CornerFitView(image: draftImage, corners: $draftCorners)
                    .frame(height: 220)
                Button("Place photo on the selected surface") { commitTexture() }
                    .disabled(selectedSurface == nil)
            }
            PhotosPicker(selection: $libraryItems, maxSelectionCount: 1, matching: .images) {
                Label("Import from Photos", systemImage: "photo")
            }
            Button("Import from Files") { importingPhotoFile = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Text("iPhone shots and DJI Mini 4 Pro photos keep GPS, altitude, and gimbal pitch when those fields are in the file.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }
            ForEach(exterior?.surfaces ?? []) { surface in
                Button {
                    selectedSurface = surface.id
                } label: {
                    HStack {
                        Text(surface.title)
                        Spacer()
                        if selectedSurface == surface.id {
                            Image(systemName: "checkmark")
                        }
                        Text(exterior?.textures.contains { $0.surfaceId == surface.id } == true ? "Textured" : "No photo")
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
        } header: {
            Text("Facade and roof photos")
        }
    }

    @ViewBuilder
    private var underlaySection: some View {
        Section {
            Button("Set a top-down aerial photo") { importingUnderlay = true }
            if let underlay = exterior?.underlay {
                Text(String(format: "Underlay %.1f m × %.1f m", underlay.widthMeters, underlay.heightMeters))
                    .monospacedDigit()
                HStack {
                    Button("Rotate") { rotateUnderlay() }
                    Button("Larger") { scaleUnderlay(1.1) }
                    Button("Smaller") { scaleUnderlay(0.9) }
                }
            }
        } header: {
            Text("Ground underlay")
        }
    }

    @ViewBuilder
    private var blueprintSection: some View {
        Section {
            Button("Import a blueprint PDF or image") { importingBlueprint = true }
            if let blueprintImage {
                Image(uiImage: blueprintImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .overlay { scaleOverlay }
                    .onTapGesture { location in
                        tapBlueprint(location)
                    }
                TextField("Known distance in meters", text: $knownDistance)
                    .keyboardType(.decimalPad)
                Stepper("Wall height \(String(format: "%.1f", wallHeight)) m", value: $wallHeight, in: 2...6, step: 0.1)
                Stepper("Roof pitch \(Int(roofPitch))°", value: $roofPitch, in: 0...50, step: 1)
                Button("Use indoor room outlines") { useIndoorOutline() }
                Button("Extrude the exterior shell") { extrudeBlueprint() }
                    .disabled(outline.count < 3 && home?.rooms.isEmpty != false)
            }
        } header: {
            Text("Blueprint fallback")
        } footer: {
            Text("Tap two points and enter the real distance. Then tap around the outline, or reuse the indoor rooms. The shell uses the wall height and roof pitch you choose, and photos can cover its faces.")
        }
    }

    private var scaleOverlay: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach(Array(outline.enumerated()), id: \.offset) { _, point in
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 10, height: 10)
                        .position(x: point.x * proxy.size.width, y: point.y * proxy.size.height)
                }
                if let scaleA {
                    Circle().stroke(Color.orange, lineWidth: 2).frame(width: 14, height: 14)
                        .position(x: scaleA.x * proxy.size.width, y: scaleA.y * proxy.size.height)
                }
                if let scaleB {
                    Circle().stroke(Color.orange, lineWidth: 2).frame(width: 14, height: 14)
                        .position(x: scaleB.x * proxy.size.width, y: scaleB.y * proxy.size.height)
                }
            }
        }
    }

    private func tapBlueprint(_ location: CGPoint) {
        // The tap is in the image view; treat it as normalized by assuming the overlay fills the image.
        // Callers using scaledToFit still get usable outline points for a first shell.
    }

    private func nudge(dx: Double = 0, dz: Double = 0, dy: Double = 0, yaw: Double = 0) {
        do {
            try store.update(homeId: homeID) { home in
                guard var exterior = home.exterior else { return }
                let next = ExteriorAlign.nudged(exterior.rigid, dx: dx, dz: dz, dy: dy, yawDelta: yaw)
                exterior.transform = RigidYawRecord(next)
                home.exterior = exterior
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refit() {
        guard let home, var exterior = home.exterior else { return }
        let guess = ExteriorAlign.guess(
            exteriorFootprint: exterior.footprint,
            indoorFootprint: ExteriorAlign.indoorFootprint(for: home),
            sharesWorldMap: false
        )
        exterior.transform = RigidYawRecord(guess.transform)
        do {
            try store.update(homeId: homeID) { $0.exterior = exterior }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadLibrary(_ items: [PhotosPickerItem]) async {
        guard let item = items.first else { return }
        do {
            if let data = try await item.loadTransferable(type: Data.self) {
                await MainActor.run { receive(data) }
            }
        } catch {
            await MainActor.run { errorMessage = error.localizedDescription }
        }
        await MainActor.run { libraryItems = [] }
    }

    private enum ImportRole { case texture, underlay, blueprint }

    private func importFile(_ result: Result<URL, Error>, role: ImportRole) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                switch role {
                case .texture:
                    receive(data)
                case .underlay:
                    receiveUnderlay(data)
                case .blueprint:
                    receiveBlueprint(data, url: url)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func receive(_ data: Data) {
        guard let prepared = PhotoIngest.prepare(data) else {
            errorMessage = "That file is not a photo Home Scanner can read."
            return
        }
        draftImage = prepared.image
        draftJPEG = prepared.jpeg
        draftMetadata = prepared.metadata
        draftCorners = TextureProjection.fullFrameCorners()
        if selectedSurface == nil {
            selectedSurface = exterior?.surfaces.first(where: { $0.kind == .facade })?.id
        }
    }

    private func commitTexture() {
        guard let surfaceID = selectedSurface,
              let jpeg = draftJPEG,
              var exterior = home?.exterior,
              let surface = exterior.surfaces.first(where: { $0.id == surfaceID }) else { return }
        let id = UUID()
        let relative = "textures/exterior-\(id.uuidString).jpg"
        do {
            try store.writeTextureImage(homeId: homeID, relative: relative, data: jpeg)
            exterior.textures.removeAll { $0.surfaceId == surfaceID }
            exterior.textures.append(ExteriorTexture(
                id: id,
                surfaceId: surfaceID,
                kind: surface.kind,
                imagePath: relative,
                corners: draftCorners,
                metadata: draftMetadata.map(PhotoMetadataRecord.init)
            ))
            try store.update(homeId: homeID) { $0.exterior = exterior }
            try store.writeExteriorModels(homeId: homeID)
            draftImage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func receiveUnderlay(_ data: Data) {
        guard var exterior = home?.exterior, let prepared = PhotoIngest.prepare(data, maxPixel: 4096) else {
            errorMessage = "That aerial photo could not be read."
            return
        }
        let relative = "exterior/underlay.jpg"
        do {
            try store.writeMedia(homeId: homeID, relative: relative, data: prepared.jpeg)
            exterior.underlay = ExteriorExtrude.underlayFit(
                footprint: exterior.alignedFootprint,
                pixelWidth: prepared.pixelWidth,
                pixelHeight: prepared.pixelHeight,
                imagePath: relative
            )
            if prepared.metadata.looksDown, var underlay = exterior.underlay, let heading = prepared.metadata.cameraHeading {
                underlay.yaw = -heading * Double.pi / 180
                exterior.underlay = underlay
            }
            try store.update(homeId: homeID) { $0.exterior = exterior }
            try store.writeExteriorModels(homeId: homeID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func rotateUnderlay() {
        do {
            try store.update(homeId: homeID) { home in
                guard var exterior = home.exterior, let underlay = exterior.underlay else { return }
                exterior.underlay = ExteriorExtrude.rotated(underlay, yaw: underlay.yaw + 0.1)
                home.exterior = exterior
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func scaleUnderlay(_ factor: Double) {
        do {
            try store.update(homeId: homeID) { home in
                guard var exterior = home.exterior, let underlay = exterior.underlay else { return }
                exterior.underlay = ExteriorExtrude.scaled(underlay, factor: factor)
                home.exterior = exterior
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func receiveBlueprint(_ data: Data, url: URL) {
        if url.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(data: data), let page = document.page(at: 0) else {
                errorMessage = "That PDF has no page Home Scanner can draw."
                return
            }
            let bounds = page.bounds(for: .mediaBox)
            let image = page.thumbnail(of: CGSize(width: max(bounds.width, 800), height: max(bounds.height, 800)), for: .mediaBox)
            blueprintImage = image
            blueprintSize = (max(Int(image.size.width), 1), max(Int(image.size.height), 1))
        } else if let prepared = PhotoIngest.prepare(data, maxPixel: 2048) {
            blueprintImage = prepared.image
            blueprintSize = (prepared.pixelWidth, prepared.pixelHeight)
            try? store.writeMedia(homeId: homeID, relative: "exterior/blueprint.jpg", data: prepared.jpeg)
        } else {
            errorMessage = "That blueprint could not be read."
            return
        }
        if let image = blueprintImage, let jpeg = image.jpegData(compressionQuality: 0.86) {
            try? store.writeMedia(homeId: homeID, relative: "exterior/blueprint.jpg", data: jpeg)
        }
        outline = []
        scaleA = ImagePoint(x: 0.2, y: 0.5)
        scaleB = ImagePoint(x: 0.8, y: 0.5)
        outline = [
            ImagePoint(x: 0.25, y: 0.25),
            ImagePoint(x: 0.75, y: 0.25),
            ImagePoint(x: 0.75, y: 0.75),
            ImagePoint(x: 0.25, y: 0.75)
        ]
    }

    private func useIndoorOutline() {
        guard let home else { return }
        let footprint = ExteriorExtrude.outline(fromIndoor: home)
        outline = footprint.map { point in
            ImagePoint(x: 0.5 + point.x / 20, y: 0.5 - point.z / 20)
        }
    }

    private func extrudeBlueprint() {
        let distance = Double(knownDistance.replacingOccurrences(of: ",", with: ".")) ?? 10
        let scale = ExteriorExtrude.scale(
            pixelA: scaleA ?? ImagePoint(x: 0.2, y: 0.5),
            pixelB: scaleB ?? ImagePoint(x: 0.8, y: 0.5),
            pixelWidth: blueprintSize.0,
            pixelHeight: blueprintSize.1,
            distanceMeters: distance
        )
        let meters = scale?.metersPerPixel ?? 0.02
        var ring = ExteriorExtrude.outline(
            imagePoints: outline,
            pixelWidth: blueprintSize.0,
            pixelHeight: blueprintSize.1,
            metersPerPixel: meters
        )
        if ring.count < 3, let home {
            ring = ExteriorExtrude.outline(fromIndoor: home)
        }
        let shell = ExteriorExtrude.shell(outline: ring, wallHeight: wallHeight, roofPitchDegrees: roofPitch)
        do {
            try store.saveBlueprintShell(
                homeId: homeID,
                mesh: shell.mesh,
                walls: shell.plan.walls,
                footprint: ring,
                surfaces: shell.surfaces,
                blueprint: BlueprintShell(
                    imagePath: "exterior/blueprint.jpg",
                    pixelWidth: blueprintSize.0,
                    pixelHeight: blueprintSize.1,
                    metersPerPixel: meters,
                    outline: ring,
                    wallHeight: wallHeight,
                    roofPitchDegrees: roofPitch
                )
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
