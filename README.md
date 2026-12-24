# Elements

Elements is an interactive simulation app built with SwiftUI and Metal. It brings water, gas, cloth, fluid and sand simulations together in one Xcode project.

## Simulations

**Water:** Multi-phase liquid dynamics with freezing, steam and vortices.

**Gas:** Eulerian pressure fields and smoke.

**Cloth:** An XPBD elastic solver with wind and pin editing.

**Fluid:** A dual-species PIC/FLIP particle sandbox.

**Sand:** Granular flow with adjustable friction.

## Getting started

Open `Elements.xcodeproj` in Xcode with an SDK that supports iOS 26. The project is configured for iPhone, iPhone simulator and macOS.

Select the Elements scheme and a destination, configure signing for your team if needed, then build and run.

## Repository

`Elements/` contains the app views, simulation engines and Metal shaders. `Tests/` contains test sources.

## License

MIT. See [LICENSE](LICENSE).
