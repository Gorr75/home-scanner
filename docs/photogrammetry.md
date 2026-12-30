# Drone photogrammetry

Home Scanner can import a measured mesh from a drone flight and place it on the outdoor scan. The mesh stays in the home folder on the phone. It is not part of the share zip, the layout JSON, or the Home Assistant upload unless you turn on **Use photogrammetry in the Home Assistant GLB** in Settings, which is off by default.

The recommended capture is a DJI Mini 4 Pro. Process the photos on a workstation. WebODM is the measured path. RealityScan or Postshot can produce a nicer mesh or a Gaussian splat.

## Flight

Fly slow orbits, not a single nadir grid. The facade needs oblique photos.

1. Check the wind and keep the Mini 4 Pro in sight. A house orbit is short; do not fly beyond visual line of sight.
2. Set photo mode to 48 MP, JPEG or JPEG+DNG. Leave GPS on. One photo every 2 seconds is enough if the aircraft is moving slowly.
3. First orbit: 15–25 m above the roof, camera pitched about −45°, 24–36 photos around the house. Keep the whole roof and some yard in frame.
4. Second orbit: about roof height or a few metres above it, camera pitched about −20° to −30°, another 24–36 photos. This is the orbit that sees the walls.
5. Optional third orbit closer in, still above people and trees, if a wall is hidden by an eave or a bush.
6. A short nadir pass over the roof helps the orthophoto. Overlap should stay around 75–80% along track and across track.
7. Avoid flying at noon on a white facade if the walls blow out. Late morning or afternoon with the sun behind the camera on each side works better.
8. Do not fly over neighbours' gardens. The imported mesh will show whatever the photos saw.

Copy the photos to the PC. Keep the originals; EXIF GPS is what lets WebODM georeference the model.

## WebODM

Use a task with GPS from the photos. Suggested options:

| Option | Value | Why |
| --- | --- | --- |
| `feature-quality` | high | 48 MP stills have the detail; medium is the fallback if RAM is tight. |
| `pc-quality` | high | Denser cloud, cleaner walls. |
| `mesh-octree-depth` | 11 | Default is often 11; raise to 12 only if the 5090 and RAM allow it. |
| `mesh-size` | 200000–300000 | Enough triangles for a house without a huge GLB. |
| `texturing-nadir-weight` | 0–4 | Lower if the roof looks smeared. |
| `gltf` | true | Writes a single textured GLB. |
| `dsm` | true | DSM GeoTIFF, useful as a height check. |
| `orthophoto-resolution` | 2 | About 2 cm/pixel. 1 is sharper and much larger. |
| `cog` | false | A classic GeoTIFF is enough for the phone. |
| `skip-3dmodel` | false | The textured mesh is the import. |

Download:

- `odm_texturing/odm_textured_model_geo.obj` with its `.mtl` and texture images, zipped together, **or** the GLB from `--gltf`
- `odm_orthophoto/odm_orthophoto.tif`
- optional `odm_georeferencing/odm_georeferenced_model.ply`

The `_geo` mesh is in the task CRS. WebODM usually picks UTM from the GPS. In Sweden that is often EPSG:32633 or EPSG:32634. A Lantmäteriet orthophoto may be SWEREF 99 TM (EPSG:3006). Home Scanner reads both, plus a GeoTIFF that names the EPSG.

On the phone: open the home, **Drone photogrammetry**, import the zip or GLB, then the orthophoto. Auto-align uses the georeference when it can, then ICP against `exterior.glb`. If the error is still large, pick three matching corners and fine-tune scale and yaw. The studio shows the residual in centimetres.

## RealityScan and Postshot

Export a textured GLB or OBJ from RealityScan. Postshot Gaussian splats can be imported as `.ply`; Home Scanner draws them as a coloured point cloud. Full splat rendering is not in this version.

Those meshes are often in local reconstruction coordinates, with no GPS. Align them with ICP against the outdoor LiDAR scan, or with three matching points.

## Privacy

The photogrammetry model shows the layout of the home. It is stored only under `Homes/<id>/photogrammetry/` and `photogrammetry.json`. Sharing the zip, exporting layout JSON, and sending to Home Assistant omit it. **Export this photogrammetry model** in the studio is the explicit share.
