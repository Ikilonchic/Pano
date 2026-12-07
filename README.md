# Pano

Pano is an iOS app that builds a panorama from frames captured while the phone rotates.

It was written for the master's thesis «Варіаційна модель задачі синтезу панорамного цифрового зображення» (*A variational model of panoramic digital image synthesis*), Oles Honchar Dnipro National University, 2026.

Every stage of the pipeline is stated as the minimisation of an energy, and all the numerical code is written by hand in Swift. The imaging code does not use OpenCV, Vision, Core Image or Accelerate; system frameworks are used only for the camera, the motion sensors, image file I/O and the interface.

## Pipeline

| Stage | Formulation | Solver | Source |
|---|---|---|---|
| Projection | Frames are mapped onto a common cylinder | Closed form | `Imaging/Projection` |
| Initial guess | Harris corners, BRIEF descriptors, RANSAC for a translation; or the gyroscope | — | `Alignment/FeatureDetector`, `Alignment/RobustEstimator` |
| Pair alignment | Robust photometric functional over shift, roll, gain and bias (Huber penalty) | Gauss–Newton with IRLS, coarse to fine | `Alignment/DirectAlignment` |
| Frame placement | Three rotation angles per frame, Huber penalty on ray differences | Gauss–Newton with IRLS on rotations | `Alignment/RotationModel`, `Composition/FramePlacement` |
| Exposure | Gain per frame and channel over all overlaps (Brown, Lowe 2007) | Linear system | `Exposure/ExposureCompensator` |
| Seams | Minimum-cost path through the overlap, with a motion mask against ghosting | Dynamic programming | `Seams/DynamicProgrammingSeam`, `Seams/GhostDetector` |
| Seam alignment | One-dimensional displacement field along each seam with a smoothness term | Tridiagonal system, Huber reweighting | `Composition/SeamAlignment` |
| Blending | Screened Poisson equation in the gradient domain | Geometric multigrid | `Blending/PoissonBlending`, `Core/MultigridSolver` |

Each component has an alternative that can be switched on in the settings and compared in developer mode:

- alignment: ECC (`Alignment/ECCAlignment`) or keypoints only;
- seams: graph cut solved as a maximum flow (`Seams/GraphCutSeam`, `Seams/MaxFlow`);
- blending: multiband (`Blending/MultibandBlending`) or feathering (`Blending/FeatherBlending`).

## The app

- Capture with guidance: a level line, a turn target, automatic shutter and warnings when a frame would break the model's assumptions.
- A low-resolution live preview of the panorama while shooting.
- Import of existing photos from the library.
- An editor for the stitched panorama and its image adjustments.
- Tiled rendering of large panoramas.
- Developer mode: times every alignment method and every seam and blending combination on the same frames and writes the results to `methods.csv`.

The interface is available in English, Ukrainian, Polish, Czech and Spanish.

## Building

Requirements: Xcode 26 or later and an iPhone with iOS 26.5 or later.

1. Open `Pano.xcodeproj`.
2. Select your development team in *Signing & Capabilities* (the project is committed without one).
3. Run on a device. Capture needs a real camera and gyroscope.

## Tests

The target `PanoTests` checks the model against known answers. Run it with ⌘U in Xcode (scheme *Pano*, any iPhone simulator) or from the command line, where the script picks a simulator and prints one line per test:

```sh
Tools/test.sh
```

Tests are built in the `Testing` configuration (optimised, with testability), because the imaging code is tens of times slower without optimisation.

| Suite | What it checks |
|---|---|
| Components | Linear solver, multigrid on a problem with a known solution, maximum flow, cylindrical projection, RANSAC, corner detector |
| Alignment on synthetic sequences | Shift and roll against the exact geometry: textured and smooth scenes, noise, exposure difference, ECC against Gauss–Newton |
| Seams and blending on synthetic sequences | Result against a reference panorama: PSNR, seam visibility, exposure gains, graph cut against dynamic programming |
| Extensions of the basic model | Motion mask on a moving object, three-angle placement under camera tilt, alignment along seams |
| Open photo sets | Residual and seam measures on PASSTA and OpenPano; skipped when the sets are not downloaded |

Synthetic sequences are rendered from a wide image treated as a cylindrical panorama, so the shift, roll and exposure ratio between frames are known exactly (`PanoTests/Support/SyntheticScene.swift`).

The photo sets belong to their authors and are not part of the repository. `Tools/fetch-datasets.sh` downloads PASSTA and the OpenPano example data into `Datasets/` (about 460 MB):

```sh
Tools/fetch-datasets.sh
```

## Benchmark

The tests check; `Tools/RealBench` measures. It runs the same code from the command line on a Mac, prints the tables behind the comparison of methods (including time) and writes them as CSV to the current directory, together with the panoramas.

```sh
swiftc -O -o /tmp/realbench Pano/Imaging/*/*.swift Pano/Project/*.swift Pano/Developer/*.swift PanoTests/Support/*.swift Tools/RealBench/main.swift

/tmp/realbench synthetic alignment|blending|objects
/tmp/realbench passta <folder with img01…> <fx> <k1> <k2> <p1> <p2> [frame step] [frame count]
/tmp/realbench mendeley <folder with cameras.sfm and imagem_*.png> [step] [count]
/tmp/realbench project <Pano project folder with project.json and frames/>
/tmp/realbench tum <rgbd_dataset_freiburgN_… folder> [step, °] [frame count] [max sequences]
/tmp/realbench folder <folder with ordered photos> [35 mm focal length] [frame count] [first photo]
```

`synthetic` runs the scenarios with known geometry; `tum` reads hand-held sequences with motion-capture poses and keeps the runs of frames that turn about the vertical axis; `folder` takes any ordered photos through the app's photo import and reports the measures that need no reference.

References for the photo sets:

- PASSTA — Meneghetti G., Danelljan M., Felsberg M., Nordberg K. *Image alignment for panorama stitching in sparsely structured environments.* SCIA 2015.
- Aguiar M. et al. *Base images for 360 degrees panorama with camera poses.* Mendeley Data, 2021. DOI: 10.17632/89bhydjkzv.1.
- TUM RGB-D — Sturm J., Engelhard N., Endres F., Burgard W., Cremers D. *A benchmark for the evaluation of RGB-D SLAM systems.* IROS 2012 (sequences `freiburg1_rpy`, `freiburg2_rpy`).
- OpenPano example data — Wu Y. *OpenPano: automatic panorama stitcher*, github.com/ppwwyyxx/OpenPano, release 0.1.

## Repository layout

```
Pano/
  App/        app state, capture guidance, motion tracking, settings
  Camera/     capture session and preview
  Imaging/    the pipeline: Projection, Alignment, Exposure, Seams, Composition, Blending, Core
  Project/    project storage, photo import
  Views/      SwiftUI screens
  Developer/  benchmark, CSV and export
PanoTests/    tests; Support/ holds the synthetic scenes, measures and photo-set loaders shared with the bench
Tools/
  RealBench/         command-line benchmark
  test.sh            runs the tests on a simulator
  fetch-datasets.sh  downloads the open photo sets
```

## License

MIT, see [LICENSE](LICENSE).
