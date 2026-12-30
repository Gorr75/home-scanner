# Roadmap

Phone upload to Home Assistant is live. The app reads entity state over REST and a WebSocket, and the optional `home_scanner` integration accepts `GET /api/home_scanner/health` and `POST /api/home_scanner/upload/{room}`. Layouts land at `/local/home_scanner/<id>/layout.json`, `model.glb`, and an optional `model.usdz`.

## Guiding principle

The main purpose is exporting rooms and layouts to Home Assistant. The app stays fully useful on its own. Scanning, measuring, annotations, inventory, editing, furniture, walkthrough, and checklists work with no Home Assistant connection. Home Assistant adds live state, device control, and the Lovelace dashboard on top. Maintenance checklists export to Home Assistant to-dos when the phone is connected, and they work as in-app reminders otherwise.

The Lovelace card, live light colour in the 3D view, placing pins from areas, daylight by time of day, the v0.4 floor switcher, saved viewpoints, day and night plates, the photo-real tablet card, the furniture catalog, the multi-floor dollhouse, the v0.5 plan editor, wall-tablet Phase 1, drone photogrammetry import, and the find-anything item index are in the app. Sweet Home 3D export is deferred. Next, Next batch, After that, Later, and Engineering follow.

## Now

Done, in this order:

1. **Lovelace Home Scanner card.** A custom card discovers rooms under `/local/home_scanner/` (an index written by the integration, `GET /api/home_scanner/rooms`, or an explicit list in the card config) and opens the 3D viewer for the selected folder. That replaces a hand-wired iframe dashboard. The upload contract is unchanged: `layout.json` and `model.glb` in each home or room folder. `viewer.html` remains a static page for an existing iframe.
2. **Live light colour and brightness in the app 3D view.** Pins use the colour and brightness already present on the Home Assistant state (`rgb_color`, `hs_color`, or colour temperature, plus `brightness`), not only on/off text. A tap on the in-scene label or pin toggles a light, switch, or fan. Dimming stays on the selection bar, which is the control that was already next to the model.
3. **Auto-place pins from areas and names.** Linking is still manual when you want it. When you ask, the app suggests pins in the room whose name matches the Home Assistant area, the friendly name, or the entity id. Pins you already linked stay where you put them.

Direct Home Assistant WebSocket mode from the old v0.3 list is already in the app. The integration stays optional and is only required to upload a layout or to publish the room index the card reads.

## v0.3

Done:

- **Daylight by time of day.** The charcoal 3D view tints its lights from Home Assistant `sun.sun` when the phone is connected (elevation, then `next_rising` / `next_setting`, then above or below the horizon). With no connection it uses the device clock and a location-free day, sunrise at 06:00 and sunset at 18:00. Sunrise and sunset are warm and low, midday is neutral and bright, and night is a dim blue. Lamps that are on keep their own colour and cast into the room, so they still read after dark. Settings has a toggle, on by default, and the model has a time slider for a preview. The Lovelace card applies the same tint from the dashboard's `sun.sun`.

## v0.4

v0.4 is the wall-tablet card and the path for people who furnish outside RoomPlan.

Done:

- **Floor switcher and a saved viewpoint per room.** A room can store an optional floor (a level, omitted until you set one) and a camera saved from the 3D view. The home screen groups rooms by that floor. **Save viewpoint** writes the current camera. The upload includes both in `layout.json`. The card shows a floor picker and opens each room on its saved camera.
- **Day and night plates switched by `sun.sun`.** The photo card uses the same daylight mapping as the 3D view. The `night` phase shows the night plates. Sunrise, sunset, and day show the day plates.
- **Photo-real card.** Photo mode composites a lights-off base plate and one plate per light with `mix-blend-mode: screen`. Opacity and colour follow the live Home Assistant brightness and colour. Tapping a light's region toggles that entity. The app renders the plates from the saved viewpoint (all lights off, then one light at a time, day and night) and uploads them to `/local/home_scanner/<id>/plates/` with `plates/manifest.json`. Plan and 3D stay available. `viewer.html` is unchanged.
- **Placeable furniture and decor.** A catalog of sofas, chairs, tables, beds, shelves, lamps, plants, rugs, a television, and a few more drops into the 3D view and the floor plan. Each item moves, rotates, and scales, and it can replace a RoomPlan box. Placements live on the room and travel in `layout.json`, `model.glb`, and `model.usdz`.

**Deferred.** Sweet Home 3D export (`.sh3d`). People who already use that floor-plan plugin can furnish there and keep its picture-elements workflow.

## v0.5

Done. RoomPlan still measures the room. These tools correct walls, doors, and windows by hand. They do not control devices. A split room keeps the floor it was cut from. Furniture stays in the half that contains it. Flooring, the saved viewpoint, and photo plates stay on the room.

- **A room is a box with eight handles.** Tap a room on the floor plan, then drag an edge or a corner. The walls resize around the measured plan, and doors and windows on a moved wall follow it.
- **Snap guides.** Dashed lines appear when a wall, door, or window lines up with another, and the edit snaps within a small threshold.
- **Split a room.** One button halves the room and inserts a door on the new wall, which turns one scanned volume into two.
- **Slide a door or window along its wall.** The opening stays on the wall and snaps when it meets another opening or a corner.
- **Copy an opening on the same wall.** The duplicate starts from the door or window you already placed.
- **Undo and redo.** The edit is saved in the home. Sending to Home Assistant writes that geometry into `layout.json` and `model.glb`.

## Multi-floor dollhouse

Done. Floors stack in one home, using the same optional `floor` integer the card already reads. A missing `floor` means the room is not on a storey yet. The plan has floor tabs and a faint ghost of the floor below. A new floor copies the one underneath, or starts as one room from that footprint, and writes the next `floor` index. Each room has a flooring material, and a scan photo still covers the floor when one was captured. In the dollhouse, walls fade as the camera approaches.

## Outdoor

Done. The outdoor site plan, including the earlier floor-plan and photos import fallback, is in the app. Details are under Later only as a pointer; the shipped work is:

- Outdoor LiDAR capture of the facade, roof edge, and yard, saved incrementally.
- Alignment of that exterior to the indoor rooms, first automatically and then with plan handles.
- Photo and drone textures on facade and roof faces, plus a scaled aerial ground underlay.
- Blueprint PDF or image fallback with two-point scale, outline, wall height, and roof pitch.
- Drone photogrammetry import of a WebODM, RealityScan, or similar mesh (GLB/GLTF, OBJ zip, PLY), optional orthophoto GeoTIFF, GPS/ICP/three-point alignment, and a yard layer with opacity. The mesh stays on the phone. See [docs/photogrammetry.md](docs/photogrammetry.md).
- Exterior in the 3D view, dollhouse, wall-tablet whole-house view, and first-person walk, including outdoor pins.
- Yard cameras on the plan and the 3D view. A camera pin stores position, heading, field of view, and range, set with handles. The view cone draws faintly while editing. The pin links a `camera.*` entity and its person, vehicle, animal, motion, and event entities, suggested from the shared device or name prefix.
- Live detection markers. When a linked person, vehicle, or animal detection turns on, one stylised marker appears inside that camera's cone, drifts gently, and fades after the detection clears. A tap opens the live camera thumbnail. The markers show in the home 3D view, wall-tablet mode, and walk mode. A Settings demo plays sample detections. With the demo off and no detection on, nothing appears.
- Seasons. The outdoor lawn, vegetation, and daylight warmth follow the season from the date and the home's latitude, including the southern hemisphere. Snow covers the ground and roof when the weather entity reports snow and the temperature is below about 1°C, then lingers for a configurable time on top of the falling-snow particles. Settings can force a season for preview.

## Find anything

Done. A shelf, cupboard, garage wall, or wine rack in an already-scanned room can be indexed on the device. The scan uses ARKit world tracking and LiDAR depth. When the home has a saved world map, the session tries to relocalise into that map; otherwise positions stay in the current session, treated as the room frame. On-device Vision reads spines and labels (`VNRecognizeTextRequest`), classifies crops, and asks Visual Look Up when the device supports it. Each item is pinned in 3D, heights are clustered into shelf levels, and a cropped thumbnail is saved. A review sheet can rename, merge, and delete before anything is written. Saved items join the existing room inventory (`source` `shelf`) and a matching room pin. They are not a second catalog.

A global search field ranks inventory, pins, and notes. Picking a result flies the 3D viewer to that item and pulses a highlight. Assist push-to-talk, including on-device speech, answers `where is X` and `var är X` from this index with the room name and shelf, then highlights the item. That path does not need Home Assistant. Other Assist questions still need a connection.

`layout.json` stays `roomscan.home` version 1. When any inventory item has a position, the document also carries a versioned `item_index` (`version` 1) with `room_id`, `shelf_level`, `position`, and `label`, so Home Assistant can read it later. The app stays fully useful with no Home Assistant connection.

## Living 3D home

Done. The 3D home, wall tablet, and walk view light the scanned mesh from light pins. Each on-light becomes a point or spot at the pin, using Home Assistant colour temperature and brightness. When several lights are on, the ambient fill warms. At most eight scene lights stay active; any further on-light keeps an emissive pin glow. Cover, window, door, gate, garage, and blind entities, plus door and window `binary_sensor`s, animate a hinged panel, sliding gate, rolling blind, or slats to the Home Assistant position. The pin editor stores the proxy shape and size.

The wall tablet and the iPad 3D model have a bottom bar of named camera bookmarks, Home Assistant scene and script buttons, and **All off**. All off holds to confirm with the same hold control as delete. Suggestion cards watch local rules: a window or door open while heating is on, a gate or garage open longer than N minutes, and lights on in a room with no motion for N minutes. The card button calls the matching service and flies the camera to the device. Rules toggle in Settings. Closing a gate needs a hold. With no Home Assistant connection the sample states still drive the lights, proxies, and cards.

The light mapping, cover-position mapping, and rule engine live in `RoomScanCore` with tests. Reduce Motion skips the proxy and camera flights. Values use monospaced digits.

## Next

In this order:

1. **Measure and annotate on the scan.** Tap two points for a distance, then area and volume. Labels, photos, and notes pin to a spot in the room, such as a fuse box photo or a leak note. A photo can carry a dictated voice note, and the app positions that photo on the plan.
2. **Crash-safe scanning.** The scan saves incrementally during capture, so a failed scan keeps what was captured. The app warns before scanning when device storage is low.
3. **iCloud backup and sync.** Homes, scans, layouts, GLB and USDZ models, photos, annotations, and inventory sync through a CloudKit private database or an iCloud Drive container. The copy survives a new phone, restores on reinstall, and opens on an iPad or a Mac. The app ID needs an iCloud container entitlement.
   - **Follow-on: an iPad or Mac viewer.** The phone is the scanner, and other devices only need to open the same home.
4. **Extend a scan across sessions.** Add a room to an existing home later and auto-align it, with relocalization and shared anchors, reliably.
5. **Home inventory.** Each appliance or device keeps a model, a serial, a warranty date, and an attached receipt and manual. The record links to a Home Assistant device pin, so one pin shows live state and the warranty.

## Next batch

Wall-tablet Phase 1 is in the app. Next on the wall, in this order: Phase 2, a first-person walkthrough, and Assist. All three are optional. A home with no Home Assistant connection keeps the model, the pins, and every tool that already works on the device.

The shape comes from a kitchen-bench iPad: SwiftUI around a three.js house in a WebKit view, running on Home Assistant, with voice activation ([Jarrad Grigg, 13 Dec 2026](https://x.com/jarradgrigg/status/2132039077658853573)). A wall-mounted iPad demo adds the spatial presentation: floating room pills, a fly-in that opens a room, glass controls, live cameras, weather, and a bottom overlay bar ([Jay Hickey, 23 Dec 2026](https://x.com/jayhickey/status/2135873544299172211)). A family-app 3D dashboard adds peel-back floors, room zoom, a first-person Walk-Around, live device pins, and a sky synced to local weather ([Tyler Scott, 24 Dec 2026](https://x.com/TylerScott4499/status/2136110396948013404)). Ten house photos plus a blueprint PDF became a 3D house dashboard ([Thorsten Ball, 25 Dec 2026](https://x.com/thorstenball/status/2136480465544450458)). Home Scanner keeps the viewers it has. The iPad stays on SceneKit. The Lovelace card stays on `<model-viewer>` (three.js). This batch is the always-on whole-house presentation, the walkthrough, and Assist, on top of those.

1. **Wall-tablet mode.** Phase 1 is in the app. Phase 2 is next.

   **Goal.** An iPad on the wall, and the Lovelace card on a panel dashboard, stay on a full-screen view of the whole house. Compact pills over rooms show live state. A tap on a room or a pill flies the camera in, and a translucent panel holds that room's controls. A tap on a light, a switch, or a fan toggles it.

   **Scope.**

   - **Whole-house model.** Every scanned room and floor is one picture. The in-app dollhouse already stacks storeys for a session. This mode opens that picture full screen and leaves it there.
   - **Stitching rooms.** Rooms on one floor use the alignment the app already stores (`RoomAlignment`: a yaw and a translation per room). Floors stack on the optional `floor` integer at `FloorStack.storyHeight` (3 m). A room with no floor sits on the ground storey until someone sets one. Pins move with the room they belong to. The upload for this view is still one home folder: `layout.json` and `model.glb`, the same **Send to Home Assistant** contract. A saved viewpoint per room (v0.4) is the camera the focus gesture uses.
   - **Floating status pills.** Compact pills hover over rooms and zones on the whole-house view: lights on, room temperature, a lock or door, EV or battery charge. A pill reads from the pins and sensors already in that room. Until a room is focused, these labels are the overlay on the whole-house view.
   - **Room focus.** Tap a room or its pill and the camera flies to that room, using its saved viewpoint when it has one. Unselected rooms and floors dim. The roof and the exterior walls of the focused room cut away so the interior reads cleanly. Tap the room again, or the control at the edge, and the camera returns to the whole house. The card uses the room list it already shows.
   - **Room-contextual glass panel.** Detailed controls appear in a translucent panel only while the camera is in a room: light and switch toggles, door, window, and lock state, thermostat and climate, and energy or battery stats. Phase 2 adds a live camera thumbnail when a camera entity is linked to that room. Leaving the room dismisses the panel.
   - **Live camera feeds and event zoom.** A Home Assistant event or alert (front-door motion, doorbell, gate, or a package notification) flies the camera to that zone and surfaces its live camera thumbnail and lock or door state. The feed is a Home Assistant camera entity. With no connection this path stays idle.
   - **Ambient HUD, weather sky, and bottom overlay bar.** A corner HUD shows the time, the current weather, and the next calendar item when those Home Assistant entities are connected. The weather sky sits on top of the existing `sun.sun` daylight tint: day, dusk, and a starry night from `sun.sun`, plus rain and snow when the weather entity reports them. With no connection the sky follows the device clock. A compact bottom icon bar opens full-screen overlays for cameras, climate, lights, lists or checklists, and media, and closing an overlay returns to the 3D home.
   - **Idle dimming.** After a quiet interval the screen dims. A tap restores the picture. While the picture is dim, the view stops drawing new frames.
   - **Burn-in protection.** While dimmed, the picture shifts a few pixels on a slow cycle and stays at the lower brightness. The shift moves static pin labels off the same pixels and leaves the house readable.
   - **Auto-reconnect.** Live pins go through `HomeStateProvider`. `PinBoard` already polls every eight seconds and subscribes to `state_changed`. Today the socket stops after an error and the poll keeps the pins current. In this mode the view stays up, starts the socket again after it drops, and keeps that poll running. The token stays in the Keychain. A small status on the picture shows the connection.
   - **Kiosk notes.** Guided Access, and Single App Mode on a supervised iPad, stay iOS settings. Settings in the app records the steps: turn Guided Access on, hide the status bar, and set Auto-Lock to Never. On Home Assistant the dashboard view is a panel (`panel: true`) whose only card is `custom:home-scanner-card`, so the house fills the browser. The card uses the dashboard session. The long-lived token stays on the phone.
   - **Older iPads.** The kiosk draws the measured `model.glb` and the plan mesh. It leaves the per-room RoomPlan USDZ and the photo textures for the room screen. Pin updates follow the existing poll. Photo plates stay off in this mode. The bar: an iPad that can run the app and has no LiDAR still accepts a pin tap while the camera is moving, and a dimmed screen draws nothing until the next tap.
   - **Standalone.** With no base URL and no token, the kiosk shows the house, the mock pin states (`MockHomeStateProvider`), and the room panel from those mocks. The HUD, live cameras, event zoom, and calendar stay off. The weather sky follows the device clock: day, dusk, and a starry night. Rain and snow stay off until a weather entity is connected. Scanning, measuring, the plan editor, and the rest of the app stay as they are.

   **Phasing.**

   - **Phase 1.** Done. Whole-house full-screen kiosk, floating status pills, smooth room focus with dimming and the contextual room panel, idle dimming and burn-in shift, auto-reconnect, and the standalone fallback.
   - **Phase 2.** Live camera feeds and event zoom, the ambient HUD and weather sky, and the bottom overlay bar.

   **Acceptance.**

   - Two or more rooms on two floors open as one house, on the iPad and in the card's panel view. Each pin sits in the room it was placed in.
   - A pin with an `entity_id` shows the live snapshot from `HomeStateProvider`. Tapping a light, a switch, or a fan toggles it. A pin with no `entity_id` still draws, and a tap selects it on the device.
   - On the whole-house view, a room with a linked light, temperature, or battery pin shows a compact pill. Tapping the room or the pill flies the camera in, dims the rest of the house, and cuts away the roof and exterior walls of that room. The glass panel then shows that room's controls. Leaving the room restores the whole house and hides the panel.
   - With no base URL and no token, the kiosk shows the house and the mock pin states. Phase 1 runs. The weather sky follows the device clock. Scanning, measuring, the plan editor, and the rest of the app stay as they are.
   - After the idle interval the screen dims and the picture drifts. A tap restores brightness and position.
   - When the network drops and returns, live state comes back on the same screen. The poll covers the gap, and the socket starts again.
   - The panel card reads the uploaded `layout.json` and `model.glb` for that home. Toggles use the dashboard session.
   - Phase 2, when a connection is present: a linked camera shows a thumbnail in the room panel; a doorbell, motion, gate, or package event focuses that zone; the HUD shows time, weather, and the next calendar item when those entities exist; the sky shows day, dusk, a starry night, rain, or snow from the weather entity and `sun.sun`; each bottom-bar overlay opens and closes on the 3D home. With no connection, those overlays stay off, and the sky follows the device clock.

   **Depends on.** Device pins with an optional `entity_id`. `HomeStateProvider` (`MockHomeStateProvider` on device, `HomeAssistantClient` for REST, the WebSocket, and toggle). `PinBoard`'s poll and `state_changed` subscription. The `roomscan.home` JSON export and the upload that writes `layout.json` and `model.glb`. The Lovelace card in `web/home-scanner-card/`, which already places pins from that JSON and toggles from `entity_id`. The stored room alignment, the `floor` index, and the dollhouse that already stacks storeys in SceneKit. Saved viewpoints from v0.4. Sensor pins for temperature and battery. Phase 2 also reads optional camera `entity_id`s, the weather entity, a calendar entity, and the existing `sun.sun` daylight tint. The weather sky uses that weather entity and `sun.sun`, and the device clock when the app is standalone. Camera streams use the dashboard session on the card and the Keychain token on the iPad. The upload contract stays `layout.json` and `model.glb`.

2. **First-person walkthrough.** Walk the home at eye height. An on-screen joystick moves the camera, and a drag looks around. The camera collides with walls and walks through doors. A control switches floors. The view opens from the home and from wall-tablet mode. Live pins stay tappable while walking. A recorded camera path remains an option. The same view belongs on a tablet.

3. **Voice control through Home Assistant Assist.**

   **Goal.** Push-to-talk, or a wake word, in the app and in wall-tablet mode sends speech to Home Assistant Assist. The 3D view highlights the devices and the rooms the reply names.

   **Scope.**

   - **Push-to-talk** is the control on the model and in wall-tablet mode. Hold, speak, release.
   - **Wake word** stays off until Settings turns it on. It listens only in wall-tablet mode.
   - **Assist.** The utterance goes to the conversation API (`POST /api/conversation/process`) or to the Assist pipeline the server is set up to run (`assist_pipeline/run` on the WebSocket). Home Assistant parses the intent. When the reply includes entity ids (the conversation `response.data` targets, or the pipeline result), the 3D view highlights those pins and the rooms that hold them, on the iPad and on the card. State then refreshes through `HomeStateProvider`, the same path a tap uses.
   - **On-device speech and Home Assistant speech.** Settings offers both. On-device recognition (the system speech API) turns audio into text on the iPad and sends the text to `/api/conversation/process`. The recording stays on the device. Home Assistant speech-to-text streams audio to the Assist pipeline. That path covers a language the device recognizer lacks, and a pipeline that already has its own wake word. Settings states which choice keeps audio on the device and which choice uploads it. The default is on-device text.
   - **Standalone.** With no base URL and no token, the control says Assist needs a connection. The app keeps no recording for upload and sends no request. The model, the pins, scanning, and the mock states keep working.

   **Acceptance.**

   - With a connection, one push-to-talk utterance and a successful reply highlight each pin whose `entity_id` the reply names. The pin state then updates from `HomeStateProvider`. The room that holds a highlighted pin highlights with it.
   - A reply that names an entity with no pin in the home leaves the model as it is. Highlighting uses pins that are already placed.
   - Wake word stays off until Settings enables it, and it listens only in wall-tablet mode.
   - With on-device speech selected, the request body is text and the audio stays on the device. With Home Assistant speech-to-text selected, audio goes to the Assist pipeline, and Settings says so before that choice is on.
   - With no connection, the voice control sends no audio and no text. The rest of the app matches a launch with Home Assistant unset.

   **Depends on.** The same device pins and `entity_id`s, `HomeStateProvider`, `roomscan.home` / `layout.json`, and the Lovelace card as wall-tablet mode. Assist is a new call on `HomeAssistantClient`. The upload, the pin schema, and `layout.json` stay as they are. Highlighting matches entity ids already stored on pins. On the card, a highlight follows an Assist reply while the panel is open. The card keeps using the dashboard session. The long-lived token stays in the Keychain.

## After that

In this order:

6. **Maintenance checklists.** A checklist is tied to a room or an item. It exports to Home Assistant to-dos when the phone is connected, and it works as an in-app reminder otherwise.
7. **Renovation calculator.** Paint, flooring, and wallpaper quantities come from the measured surfaces, with a rough cost estimate.
8. **Ceiling height, areas, and heat loss.** Each room records its ceiling height and its wall and window areas, with a rough heat-loss estimate. The figures stay on the room. When the phone is connected, that estimate can feed Home Assistant energy and heating.

## Later

These need another navigation model, a heavier renderer, or another device.

- **Gaussian splat capture from video.** A photo-real upgrade, built from a video of the room. Imported Postshot or similar splat PLY files currently draw as a coloured point cloud.
- **Full Gaussian splat rendering.** The photogrammetry import reads splat PLY positions and colours. It does not yet shade anisotropic splats.
- **360° panoramas.** A full-circle photo of a room. This overlaps the first-person walkthrough.
- **Tap-the-walls scan.** A fallback for a dim or cluttered room where RoomPlan struggles. Tap the walls to draw the plan.
- **Bluetooth laser measure.** Optional Bosch and Leica support for exact wall lengths.
- **Ray tracing on capable devices, and export of a scene image.** The photo-real card needs stills, and a high-quality renderer is how those plates and a shareable picture get made.
- **Outdoor site plan.** Done. See the Outdoor section above. RoomPlan stays indoor-only. An outdoor walk uses ARKit world tracking with a classified LiDAR mesh (`meshWithClassification` and scene depth) and saves the facade, roof edge, and ground incrementally, the same crash-safe checkpoint idea as an indoor scan. The mesh is exported as `exterior.glb` and `exterior.usdz`, with an optional coloured `exterior.ply`. The exterior is aligned to the indoor rooms: a shared ARKit world map keeps one session in the same space, otherwise the exterior walls are fitted to the indoor outline, then drag, rotate, and height handles finish the placement. Photos from the library or Files, including DJI Mini 4 Pro shots, keep GPS, altitude, and gimbal pitch when the file has them, and project onto facade and roof faces. A top-down aerial photo can sit under the footprint as a scaled and rotated ground underlay. Where a LiDAR walk is missing, a blueprint PDF or image sets scale from two points and a known distance, traces an outline or reuses the indoor rooms, and extrudes a shell with a chosen wall height and roof pitch. The exterior draws in the 3D view and the dollhouse, with a toggle, on the wall-tablet whole-house view, and in first-person walk mode, where outdoor pins such as a gate, camera, or light work like indoor pins and doors connect inside and outside. Home Assistant still receives `layout.json`, `model.glb`, and `model.usdz`. The home `model.glb` includes the exterior mesh so the card can draw it. `exterior.glb` stays on the phone and in the share zip, like `pointcloud.ply`, because the integration rejects unknown filenames. The earlier design note is in [docs/roadmap.md](docs/roadmap.md).

## Engineering

Deferred by the owner until later.

- **Claude GitHub review.** Add `.github/workflows/claude.yml` using `anthropics/claude-code-action@v1` and a `CLAUDE_CODE_OAUTH_TOKEN` repo secret, the same setup as Gorr75/mvt. Then run a full `@claude` audit of `RoomScan/`, `RoomScanCore`, `ha/`, and `web/`.

## Where this list came from

The groups come from products that already sit next to Home Assistant, from phone scanners and floor-plan apps, and from a hand-drawn plan editor:

- [Vulpo Lumen](https://vulpo.app/features/lumen-3d), a Home Assistant companion with RoomPlan rooms. The 3D view, coloured lights, furniture catalog, dollhouse, and iCloud sync are Pro features there.
- [shmuelzon/home-assistant-floor-plan](https://github.com/shmuelzon/home-assistant-floor-plan), a Sweet Home 3D plugin that pre-renders picture-elements floor plans for Lovelace.
- [Polycam](https://apps.apple.com/us/app/polycam-3d-scanner-modeling/id1532482376), a phone 3D scanner. Reviews complain about broken scan extension and lost long scans. Crash-safe capture and extending a scan across sessions come from that. Gaussian splat capture from video is the photo-real upgrade it already ships.
- [magicplan](https://apps.apple.com/us/app/magicplan/id427424432), a measured floor-plan app. Measure and annotate, a walkthrough of the plan, 360° panoramas, and quantities for paint, flooring, and wallpaper are what it is used for.
- [RoomScan Pro](https://apps.apple.com/us/app/roomscan-pro-lidar-floor-plans/id1504050801), a LiDAR floor-plan app. Dictated voice notes on photos that land on the plan, ceiling height with wall and window areas, a per-room heat-loss estimate, a tap-the-walls mode for a hard room, and Bosch and Leica laser measures are what it already does.
- The public plan-editor demo from 0xProbability (House Control on X): rooms drawn as boxes with handles, snap guides, and openings that slide along a wall. That pattern is geometry only. Device control stays with the Home Assistant work above.
- [Jarrad Grigg's kitchen-bench iPad](https://x.com/jarradgrigg/status/2132039077658853573) (13 Dec 2026): SwiftUI, a three.js house in a WebKit view, Home Assistant under it, and voice activation. Wall-tablet mode and Assist voice control in Next batch come from that. Home Scanner keeps SceneKit on the device and `<model-viewer>` in the card.
- [Jay Hickey's wall-mounted iPad](https://x.com/jayhickey/status/2135873544299172211) (23 Dec 2026): floating room pills, a fly-in that opens a room, glass controls, live cameras, porch events, weather, a calendar, and a bottom overlay bar. Wall-tablet mode in Next batch takes those spatial patterns. Home Scanner keeps SceneKit on the device and `<model-viewer>` in the card. A floor plan plus photos as a scan fallback is part of the outdoor site plan.
- [Tyler Scott's family-app 3D dashboard](https://x.com/TylerScott4499/status/2136110396948013404) (24 Dec 2026): peel-back floors, room zoom, first-person Walk-Around mode, live device pins, and a sky synced to local weather (day, dusk, starry night, rain, snow). First-person walkthrough and the Phase 2 weather sky in Next batch take those. Home Scanner keeps SceneKit on the device and `<model-viewer>` in the card.
- [Thorsten Ball's house photos and blueprint](https://x.com/thorstenball/status/2136480465544450458) (25 Dec 2026): ten house photos plus a blueprint PDF became a 3D house dashboard. Outdoor site plan takes the photo, drone, and blueprint path, and still prefers a LiDAR mesh when the phone can walk the outside.
- [Hanteta's 3D Home Reality View](https://x.com/Hanteta_/status/2136429466830397654) (25 Dec 2026): five security cameras drive a 3D home view where passing cars and people show live, lights, the garage, and the front door stay linked, and snow, rain, and the seasons follow the weather. Yard cameras, detection markers, and seasons take that outdoor picture. Home Scanner keeps SceneKit on the device, places each camera by hand with a view cone, and draws one marker per camera per class from the detection state rather than tracking a path across the yard.
- [IDV_FPV's Home Assistant studio replica](https://x.com/IDV_FPV/status/2137638087979069535): an iPad landscape cutaway with pins on devices, lights that illuminate the 3D room, a window that opens to 62%, a bottom bar of camera bookmarks and scenes with All off, and suggestion cards with action buttons. Living 3D home takes that picture. Home Scanner keeps SceneKit, the existing pins, and `HomeStateProvider`.

## What we keep

These are already in Home Scanner, or designed for it, and they are the reason not to become a thin Lumen or Sweet Home 3D clone.

- **Home Assistant-native card and `roomscan.home` JSON.** The layout file and the optional `home_scanner` upload are the contract. The card in `web/home-scanner-card/` reads `/local/home_scanner/<id>/`. `web/viewer/viewer.html` is the static page an existing iframe can keep using.
- **Outdoor site plan and drone underlay.** An ARKit mesh of the facade and yard, photo and drone textures, an aerial underlay, and a blueprint fallback. See [docs/roadmap.md](docs/roadmap.md).
- **Photo textures.** Library, camera, Files, and in-scan frames project onto walls and floors and ship inside the GLB and USDZ.
- **Re-scan diff.** A second scan of a room marks objects added, removed, or moved.
- **Sensor heatmaps.** Numeric Home Assistant readings, such as temperature or signal level, interpolate across pin positions.
- **PDF floor plans.** Area in square metres, wall lengths, and door widths, on one measured page.
