# Outdoor site plan

Feature order for the app lives in [ROADMAP.md](../ROADMAP.md). This note is the outdoor design. The app now captures and draws that site.

## Outdoor mode

A yard, drive, or facade is not a RoomPlan room. The home keeps indoor rooms as RoomPlan captures. The outside is another child of the home.

Two capture paths:

- **Scene mesh.** ARKit world tracking with `sceneReconstruction = .meshWithClassification` and scene depth. The person walks the facade, roof edge, and ground. The mesh keeps classification (wall, floor, ceiling, and vegetation inferred for unclassified outdoor cover). Capture writes mesh chunks while the walk is open, so a crash keeps what was scanned. The saved files are `exterior/mesh.json`, `exterior.glb`, `exterior.usdz`, and an optional coloured `exterior.ply`.
- **Blueprint fallback.** A floor-plan PDF or image, scaled from two points and a known distance. The outline is traced, or the indoor room outlines are reused, then extruded with a wall height and roof pitch.

Photos from the library or Files, including drone shots, project onto facade and roof faces. EXIF GPS, altitude, and DJI gimbal pitch are read when present. A top-down aerial photo can sit on the ground under the footprint, scaled and rotated.

A processed drone mesh (GLB, OBJ, PLY) can sit on the same yard view. Alignment uses GPS when the model or orthophoto is georeferenced, otherwise ICP against the LiDAR mesh, with a three-point fallback. The photogrammetry files stay in the home folder and are left out of the share zip and the Home Assistant upload. See [photogrammetry.md](photogrammetry.md).

Alignment stores a yaw, translation, and height on the home. A shared ARKit world map is the first guess when the outdoor walk locked to the indoor map. Otherwise the exterior footprint is fitted to the indoor room outlines, and the plan tools finish the placement.

What stays the same:

- A home is still the document. Rooms stay RoomPlan captures.
- Indoor pins keep `room_id`. An outdoor pin uses a null `room_id` and a position on the exterior.
- `HomeStateProvider` does not care whether a pin was placed indoors or outdoors.
- `layout.json` stays `roomscan.home` version 1. The optional `exterior` object is omitted until a site exists. Readers that ignore unknown keys keep working.
- Home Assistant upload stays `layout.json`, `model.glb`, and optional `model.usdz`. The home `model.glb` includes the exterior mesh. `exterior.glb` is kept out of the upload, like `pointcloud.ply`, because the integration rejects unknown filenames.
