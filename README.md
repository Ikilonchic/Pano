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

## Benchmark on real photos

`Tools/RealBench` runs the same alignment, seam and blending code from the command line on a Mac and writes CSV tables to the current directory.

```sh
swiftc -O -o /tmp/realbench Pano/Imaging/*/*.swift Pano/Project/*.swift Pano/Developer/*.swift Tools/RealBench/main.swift

/tmp/realbench passta <folder with img01…> <fx> <k1> <k2> <p1> <p2> [frame step] [frame count]
/tmp/realbench mendeley <folder with cameras.sfm and imagem_*.png> [step] [count]
/tmp/realbench project <Pano project folder with project.json and frames/>
```

The datasets are not part of the repository:

- PASSTA — Meneghetti G., Danelljan M., Felsberg M., Nordberg K. *Image alignment for panorama stitching in sparsely structured environments.* SCIA 2015.
- Aguiar M. et al. *Base images for 360 degrees panorama with camera poses.* Mendeley Data, 2021. DOI: 10.17632/89bhydjkzv.1.

## Repository layout

```
Pano/
  App/        app state, capture guidance, motion tracking, settings
  Camera/     capture session and preview
  Imaging/    the pipeline: Projection, Alignment, Exposure, Seams, Composition, Blending, Core
  Project/    project storage, photo import
  Views/      SwiftUI screens
  Developer/  benchmark, CSV and export
Tools/
  RealBench/  command-line benchmark
```

## License

MIT, see [LICENSE](LICENSE).
