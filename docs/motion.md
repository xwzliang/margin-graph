# Reader and mind map motion

Use `MotionTokens` for short, user-initiated changes. Keep initial display,
restoration, typing, background refreshes and PDF pane resizing immediate.
With Reduce Motion on, skip spatial movement and allow a 100 ms opacity fade
for transient controls. A dismissed overlay must release input immediately.

The map interpolates cards and their connectors together up to 180 visible
cards. Check both layouts so collapsing a large tree cannot bypass the limit.
Keep the fold control under the pointer even when interpolation is skipped.
Let native trackpad and touch scrolling provide their own momentum.

For continuous PDFs, animate only jumps over 8 points and at most two
viewport heights after layout. A new jump starts at the displayed offset.
User scrolling takes precedence. Preserve the settled destination in history.

## Mac debug measurements

Run the two mandatory tests on the same machine and document. The initial
baseline on `eaa0b10` included a slow first PDF open. Keep it separate from
repeat runs because the benchmark includes file access.

| Run | Generated document | Ahrens PDF | Card click and layout |
| --- | ---: | ---: | ---: |
| First baseline | 59.5 ms | 8675.1 ms | 30.9 ms |
| Repeated baseline | 42.8 ms | 30.0 ms | 15.8 ms |
| Integrated changes during simulator build | 83.7 ms | 43.8 ms | 55.7 ms |
| Required maximum (exclusive) | 500 ms | 500 ms | 100 ms |

The zero-overlap and synthetic-root checks passed on the baseline and the
integrated build. The 180-card interpolation test averaged 0.030 ms per
step across 60 steps in the integrated run. This measures rectangle math
only. It excludes SwiftUI rendering, PDF drawing and display scheduling.

## Repeatable checks

Run `swift test --filter 'MotionTokensTests|MindMapFrameAnimationTests|PDFNearbyScrollTests|testMandatoryBenchmarkDocumentOpenAndCardClickSpeed|testMandatoryMindMapLayoutZeroOverlapsAndRootIgnored'`.
Open the same testing book twice, verify the edge menu and its dismissal,
then focus a tall branch. Click the same fold control twice without fitting.
The parent should stay visible and the original children should return.
Repeat with Reduce Motion enabled and restore the previous setting.

On iPhone and iPad, `testMotionMenuReopenZoomRetargetAndCardFollowUp` uses
the isolated Field notes fixture. It checks menu containment and reopening,
zoom reversal, immediate card selection, toolbar visibility and the linked
PDF page. Use the retained split-view screenshot to check pane boundaries.

## Continuous frame profiles

Run the opt-in debug workload with a visible, unobscured window. Use
the same display and window size for comparisons. Each phase moves
3,000 points down and back over four seconds, first in the 564-card map,
then in the 441-page PDF, then in both panes. The recorder keeps every
callback in memory until the phase ends. The test checks actual travel
so a stationary document cannot pass as a smooth run.

On macOS the test opens a temporary split window using the app's map and
PDF reader. It creates and removes its own PDF.

```sh
MARGINGRAPH_PROFILE=1 swift test --filter MotionProfileTests.testLargeSplitCadence
python3 scripts/frame-cadence.py "$TMPDIR"mg-cadence-mac-*.csv
```

For iOS, install a Debug build on a
[test simulator](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line)
and set `DEVICE` to its UDID. The app opens the generated Field notes
fixture only when isolated testing, the large fixture, and profiling are
all enabled. The isolated test harness disables UIKit animations. The
display link moves the actual scroll offsets directly, so this measures
sustained scrolling without gesture recognition or inertial deceleration.
Wait for `[LargeSplitCadence] done` before reading the files in another
terminal. A failed run can leave files from an earlier run in place.

```sh
xcrun simctl launch --console "$DEVICE" com.broliang.MarginGraph \
  -isolatedStudyTest -largeStudy -profileCadence -stackNotebookPanes NO \
  -notebookWidthFraction 0.5 -freeformMap NO
```

In the second terminal, use the same simulator UDID.

```sh
data=$(xcrun simctl get_app_container "$DEVICE" com.broliang.MarginGraph data)
python3 scripts/frame-cadence.py "$data"/tmp/mg-cadence-ios-*.csv
```

Each run replaces its platform's three CSV files. Save them separately
before repeating. The report measures main-thread display-link cadence.
A gap over 1.5 times the previous callback's requested interval signals a
late callback. The step column measures only the synchronous scroll or
pan update. Neither measure establishes when the GPU displayed a frame.
Use a separate CPU sample for diagnosis and exclude it from time comparisons.
