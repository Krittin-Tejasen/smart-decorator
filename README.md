# smart_decorator

A Flutter application that helps users visualize and design their room by scanning it with the phone camera, LiDAR (on supported iOS devices), or AR vision. Users can choose a room type, select a style and color, and generate a design.

## Features

- **Room Scanning** — Opens the phone camera to capture the room. Automatically uses LiDAR on supported iOS devices or AR Vision on all other devices.
- **Manual Builder** — Manually set room dimensions (width × length) as a fallback if camera scanning is not preferred.
- **Room Type Selection** — Choose between Living Room, Bedroom, and Dining Room.
- **Theme Selection** — Pick a color theme for your room design.
- **Upload Room Photo** — Upload an existing photo of your room.
- **Generate Design** — Generate a decoration design based on the scanned room and selected options.

## Tech Stack

| Layer | Technology |
|---|---|
| Framework | Flutter (Dart) |
| State Management | Riverpod |
| Navigation | go_router |
| Camera / Image Capture | image_picker |
| HTTP Client | Dio |
| Fonts | Google Fonts |
| Animations | flutter_animate |
| Backend | FastAPI (Python) |
| Image Generation | OpenRouter (Muse Image, default) / Gemini |
| Furniture Segmentation | Grounding DINO + SAM 2 (local, PyTorch/Transformers) with Gemini Vision fallback |

## Project Structure

```
lib/
├── core/
│   ├── constants/            # App colors
│   ├── services/             # HardwareService, AI/API/Supabase services
│   └── theme/                # App theme
├── features/
│   ├── home/                 # Home screen
│   ├── splash/                # Splash screen
│   ├── processing/           # Processing screen + provider
│   ├── results/               # Results screen + widgets
│   ├── history/               # History screen
│   └── segmentation/          # (planned) Furniture segmentation UI
│       ├── presentation/      # segmentation_screen.dart
│       ├── widgets/           # segmentation_overlay.dart
│       └── providers/         # segmentation_provider.dart
├── shared/
│   ├── models/                # RoomType, DesignTheme, Furniture, Product, etc.
│   └── providers/             # app_state_provider.dart
├── routes/                    # go_router configuration
└── screens/
    ├── scan/                  # RoomScannerScreen
    ├── views/                 # LidarView, ARVisionView, ManualBuilderView
    └── widgets/                # Shared scan widgets (crosshair, floor plan mini)

backend/
├── main.py                    # FastAPI app — /generate-room, mounts segmentation router
├── segmentation.py            # /segment-furniture — local Grounding DINO + SAM 2 / Gemini Vision detection
├── test_segmentation.py       # CLI script to test /segment-furniture against local images
├── compare_segmentation.py    # Before/after SAM 2 masks side by side, run locally
└── requirements.txt           # Python dependencies

ios/
├── Runner/
│   ├── AppDelegate.swift             # App entry point, plugin registration
│   ├── SceneDelegate.swift           # Scene lifecycle
│   ├── ARCameraView.swift            # Native ARKit camera view (UiKitView bridge)
│   ├── Runner-Bridging-Header.h      # Objective-C / Swift bridge
│   ├── GeneratedPluginRegistrant.h/m # Auto-generated Flutter plugin registrant
│   ├── Info.plist                    # App permissions (camera, etc.)
│   ├── Assets.xcassets/              # App icons and launch images
│   └── Base.lproj/                   # Storyboards (LaunchScreen, Main)
├── Runner.xcodeproj/                 # Xcode project file
├── Runner.xcworkspace/               # Xcode workspace (used when building)
├── Flutter/                          # Flutter-generated Xcode configs
└── RunnerTests/                      # iOS unit tests

android/
├── app/
│   ├── build.gradle.kts              # App-level Gradle build config
│   └── src/
│       ├── main/
│       │   ├── AndroidManifest.xml   # App permissions (camera, etc.) + activities
│       │   ├── kotlin/com/example/smart_decorator/
│       │   │   └── MainActivity.kt   # Flutter activity entry point
│       │   ├── java/io/flutter/plugins/
│       │   │   └── GeneratedPluginRegistrant.java  # Auto-generated plugin registrant
│       │   └── res/                  # App icons (mipmap), styles, drawables
│       ├── debug/
│       │   └── AndroidManifest.xml   # Debug-only manifest overrides
│       └── profile/
│           └── AndroidManifest.xml   # Profile-mode manifest overrides
├── build.gradle.kts                  # Project-level Gradle build config
├── settings.gradle.kts               # Gradle settings (module declarations)
└── gradle/wrapper/                   # Gradle wrapper version config
```

## Furniture Segmentation

The backend exposes `POST /segment-furniture` (multipart image upload), which detects
furniture/decor items and returns each one with a labelled bounding box, a cropped
image, a per-item segmentation mask, dominant colours, and shape features — ready for
downstream product matching.

Pipeline — both models run locally, in-process, on whatever machine hosts this backend:

```
Generated image → Grounding DINO → 2D bounding boxes → SAM 2 → one mask per furniture item
```

- **Grounding DINO** — open-vocabulary text-prompted detection (`transformers`'
  `AutoModelForZeroShotObjectDetection`, model `IDEA-Research/grounding-dino-base` by
  default), produces a labelled box per item. Weights auto-download from the Hugging
  Face Hub on first use.
- **SAM 2** — takes those boxes as prompts (`sam2`'s `SAM2ImagePredictor`) and returns
  one precise pixel mask per box. Requires a checkpoint downloaded manually (see below).
- **Gemini Vision** — fallback used if the local dependencies/checkpoint aren't set up
  yet, or if either local stage fails at runtime. It only produces boxes, so its masks
  are a rectangular approximation of the box (`mask_precise: false` on the returned item).

Because inference happens entirely on the backend, the phone/client's hardware doesn't
matter — it only uploads a photo and downloads the JSON result. Speed depends solely on
whatever machine is running `uvicorn`: a CUDA GPU there is fast, CPU-only works but is
much slower (device is auto-detected, override with `SEGMENTATION_DEVICE`).

Before they are returned, detections are cleaned up: Grounding DINO's glued-together
labels ("armchair chair chair office chair") are reduced to one, doors/windows are
dropped, the same object reported twice is de-duplicated, and items are sorted largest
first. Each item carries a small `crop_image` (JPEG thumbnail of its bounding box) and,
when the mask is a real SAM 2 mask, a `cutout_image` (transparent-background PNG trimmed
to the item — `null` otherwise, in which case use `crop_image`). The result also has
`method` and, if the local pipeline was skipped, `fallback_reason` — if that is not
`null`, fix it first, the Gemini fallback only gives rectangles.

Each result is returned in the HTTP response **and** written to disk as JSON under
`backend/segmentation_results/` for reuse without re-running detection.

`/generate-room` also accepts a `segment=true` form field to run segmentation on the
generated image and include `furniture_segments` in the response.

The Flutter-side UI for displaying segmentation results (`segmentation_screen.dart`,
`segmentation_overlay.dart`, `segmentation_provider.dart`) is still planned.

### Backend Setup

```bash
cd backend
python -m venv .venv
./.venv/Scripts/activate        # Windows; use `source .venv/bin/activate` on macOS/Linux

# On a CPU-only machine, install the smaller CPU-only PyTorch wheel first:
pip install torch torchvision --index-url https://download.pytorch.org/whl/cpu

pip install -r requirements.txt
```

Create `backend/.env` (or `backend/backend.env` — both are loaded) with at least one
provider key:

```
GEMINI_API_KEY=your-gemini-key   # used for /generate-room and as the segmentation fallback
```

Download a SAM 2.1 checkpoint (the "small" variant is a good CPU/GPU tradeoff, ~180MB
— use `sam2.1_hiera_tiny.pt` for an even lighter/faster option, or `..._large.pt` for
best quality on a GPU):

```bash
mkdir -p checkpoints
curl -L -o checkpoints/sam2.1_hiera_small.pt \
  https://dl.fbaipublicfiles.com/segment_anything_2/092824/sam2.1_hiera_small.pt
```

If you use a different checkpoint size, point `SAM2_MODEL_CFG` at the matching config
(e.g. `configs/sam2.1/sam2.1_hiera_t.yaml` for the tiny checkpoint).

Run the server with `backend/run.ps1` (Windows) or `backend/run.sh` (macOS/Linux) — they
always use `.venv` correctly regardless of your current directory, so the command never
needs to change between pulls:

```bash
./run.ps1     # Windows: emulator/backend on the same machine
./run.sh      # macOS/Linux: emulator/backend on the same machine

./run.ps1 -Lan    # Windows: also reachable from a physical device on the LAN
./run.sh --lan    # macOS/Linux: also reachable from a physical device on the LAN
```

Testing on a physical device also needs `API_BASE_URL` set to this machine's LAN IP in
`assets/.env` (gitignored — each person sets their own; see `assets/.env.example`). The
Android emulator needs neither flag nor `API_BASE_URL` — it defaults to `10.0.2.2`, the
alias for this machine's own `localhost`.

Test segmentation against a local image:

```bash
python test_segmentation.py path/to/room.jpg
```

Unit tests for the clean-up logic (no models needed):

```bash
python -m unittest discover -s tests -v
```

### Colour and material features

Each segmented item also carries `features.colors` (up to 3 measured colours, each mapped to
one of the product catalog's 12 colour words in `catalog_color`) and — from one Gemini call
per room — `features.materials`, `finish`, `color_name` and `meta.usable`. Materials use
the vocabulary in `backend/feature_vocab.py`, which also maps them to the catalog's
`material_tag` groups (leather → fabric, rattan → wood, ceramic/stone/paper → other).

- `FEATURE_PROVIDER=none` skips the Gemini call (items then have colours only,
  `meta.source == "pixels_only"`). Default is `gemini`; it needs `GEMINI_API_KEY` and
  costs roughly 1k input tokens per item.
- `GEMINI_FEATURE_MODEL` overrides the model (defaults to `GEMINI_VISION_MODEL`).
- A failed Gemini call never fails segmentation.

## Product Matching

`POST /match-products` (`backend/product_matching.py`) finds real IKEA products for one
detected item. The app calls it when you open an item on the results screen.

```
item cut-out → CLIP (clip-ViT-B-32) → Pinecone `ikea-products`, filtered by furniture type
  (+ price range) → card fields from Supabase `ikea_furniture` → one card per product
  → drop matches below the MATCH_MIN_SCORE floor, label the rest high / medium / low
  confidence → drop dead shop links
```

- The catalog (59,846 IKEA rows) was embedded once with `python -m scripts.ingest_products`.
  Measurements behind the filter choices are in `pinecone-evaluate/pinecone-evaluation/EVALUATION_REPORT_EXPANDED_TH.md`.
- `furniture_type` (sofa, bed, armchair, rug, ...) comes from `app/services/furniture_types.py`,
  the one vocabulary shared by the catalog and segmentation labels. Fill it on the existing
  vectors with `python -m scripts.add_furniture_type` (dry run by default; `--sample 20`,
  then `--apply`). Until then queries fall back to image-only matching (`filter_level` in the
  response says which filter answered).
- Width only nudges the ranking; it is never a hard filter, because a 10% error in the
  room/furniture size made a hard filter worse than no filter at all.

Extra keys in `backend/.env`:

```
PINECONE_API_KEY=...
SUPABASE_URL=https://<project>.supabase.co
SUPABASE_SECRET_KEY=...        # reads ikea_furniture
MATCH_MIN_SCORE=0.50           # optional floor; matches below it are dropped
MATCH_HIGH_SCORE=0.75          # optional; at or above = high confidence
MATCH_MEDIUM_SCORE=0.65        # optional; at or above = medium, below = low
```

The first request loads the CLIP model (~30 s); later ones take about 3 s.

## Getting Started

### Prerequisites

- Flutter SDK `>=3.11.5` — install from [flutter.dev](https://flutter.dev/docs/get-started/install)
- Dart SDK `>=3.11.5` (bundled with Flutter)
- Android Studio or Xcode for device/emulator setup

### Installation

```bash
git clone https://github.com/Krittin-Tejasen/smart-decorator.git
cd smart-decorator
flutter pub get
flutter run
```

### Platform Notes

**iOS**
- Camera usage requires `NSCameraUsageDescription` — already configured in `ios/Runner/Info.plist`.
- LiDAR scanning is available on iPhone 12 Pro and later, iPad Pro (2020) and later.

**Android**
- Camera permission is declared in `android/app/src/main/AndroidManifest.xml`.
- All Android devices use AR Vision mode (LiDAR is iOS-only).

**Windows (development)**
- Enable Developer Mode (`Settings → System → For developers`) before running `flutter pub get`, as Flutter requires symlink support for plugins.
- Flutter SDK must be at `C:\flutter` or added to your system PATH.

## Contributing

This project is developed as a thesis project. Branches:
- `main` — stable releases
- `scanRoomSize` — room scanning feature development
- `appFlow` — app navigation and flow
- `backend` — backend integration
