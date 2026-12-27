# AGENTS.md

Run the same verification suite locally and in `.github/workflows/ci.yml` before finishing any change:

```bash
dart run tool/repo_guard.dart
flutter analyze --no-version-check --suppress-analytics
flutter test --no-version-check --suppress-analytics
```

## Rule Enforcement Table

| Rule | Enforcer |
|---|---|
| Single source of truth for image decode sizes and cache eviction (`ShotImageProviders` in `lib/ui/shot_image.dart`) | Architecture (`ShotImageProviders`) + `tool/repo_guard.dart` (`no_raw_resize_image`) |
| Single source of truth for card shadow & border handoff (`PhotoCardSurface.shadowsFor`/`borderFor` + explicit `beginShadowStrength`/`endShadowStrength` on `GalleryTransitionRoute`) | Architecture (`PhotoCardSurface` in `lib/ui/card_flow_card.dart`) + `test/widgets/motion_invariants_test.dart` |
| Dark overlay pages must acquire/release Edge-to-Edge dark chrome via `DarkChromeScope` in `lib/ui/edge_to_edge.dart`, nested `DarkChromeScope` must inherit active `_darkOverrideDepth > 0` during inner pop, and `AlbumOverlayBar` must inherit `DarkChromeScope.overlayBrightnessOf(context)` rather than hardcoding `Brightness.dark` | Architecture + Compiler (`_beginDarkChrome`/`_endDarkChrome` library-private) + `tool/repo_guard.dart` (`no_hardcoded_dark_overlay_bar`) + `test/widgets/motion_invariants_test.dart` |
| System bar overlay styles go only through `EdgeToEdgeOverlay` / `DarkChromeScope` | `tool/repo_guard.dart` (`no_direct_system_overlay_style`) |
| Natural Squircle corners everywhere (`ClipRSuperellipse` + `AlbumVisualTokens.gridTileCornerRadius` / `CardFlowGeometry.cardCornerRadiusFor`); never raw `ClipRRect` | `tool/repo_guard.dart` (`no_raw_clip_rrect`) + `test/widgets/zoom_and_continuity_test.dart` |
| `GalleryTransitionRoute` and `buildViewerTransitionRoute` require explicit host ownership (`required ModalRoute<dynamic>? ownerRoute`) to abort orphan shuttles on rapid cascade back | Compiler (`required ownerRoute` in `lib/ui/gallery_transition.dart`, `lib/ui/viewer_page.dart`) + `test/widgets/motion_invariants_test.dart` |
| Multi-touch pinch stages must use `RawGestureDetector` + `EagerMultiTouchScaleRecognizer` (never `GestureDetector(onScaleStart: ...)`), and releasing CardFlow interactive backdrop dismiss must pass `null` (never `1.0`) | `tool/repo_guard.dart` (`no_raw_scale_gesture_detector`, `no_literal_backdrop_dismiss_one`) + `test/widgets/zoom_and_continuity_test.dart` |
| Never break PrismUI LiquidGlass compositing (`FloatingHeader`, `LiquidGlassStyle.pill`, `BackdropFilter`, `GlassTitlePill`, or raw `Opacity`/`AnimatedOpacity` over glass widgets) | `tool/repo_guard.dart` (`no_prism_glass_breakers`, `no_opacity_over_glass`) + `test/widgets/motion_invariants_test.dart` |
| Every `ImageFilter.blur` must specify `tileMode: ui.TileMode.clamp`, and never wrap `GlyphIcon` in `ImageFilter.blur` (Impeller clamps to the tight glyph ink rect) | `tool/repo_guard.dart` (`require_clamped_blur`, `no_blur_on_glyph_icon`) |
| `ListWheelScrollView` must set `overAndUnderCenterOpacity: 1.0` and fade edges via `ShaderMask(BlendMode.dstIn)` (avoids Impeller center-band glyph slicing) | `tool/repo_guard.dart` (`no_wheel_split_clip_opacity`) + `test/widgets/motion_invariants_test.dart` |
| Custom routes must extend `ModalRoute` (`GalleryTransitionRoute` / `HomeRoute`), never `PageRoute` (avoids `HeroControllerScope` frame-1 offstage flicker) | `tool/repo_guard.dart` (`no_page_route_hero_flicker`) + `test/widgets/motion_invariants_test.dart` |
| Zero loading spinners and zero bottom bars | `tool/repo_guard.dart` (`no_loading_spinners`, `no_bottom_bars`) + `test/widgets/spatial_layout_test.dart` |
| Offline-only release manifest (no `android.permission.INTERNET`) and portable `pubspec.yaml` (no local `path:` or machine paths) | `tool/repo_guard.dart` (`no_internet_permission`, `no_local_pubspec_paths`) |
| Deterministic O(1) scroll extents & monotonic Spatial-to-Semantic FloatingScrollbar (`ExactExtentSliverList` + `ExtentPrefixTable` for varied-height grids, MeasureScope-derived `itemExtent` on `SliverPrismList`, runtime `precedingScrollExtent`, interpolated reading anchor, 8px boundary hysteresis, A–Z before `#` monotonic collation) | Architecture (`lib/ui/exact_extent_sliver.dart`) + `tool/repo_guard.dart` (`no_sliver_varied_extent_list`, `require_exact_prism_list_extent`) + `test/widgets/scrollbar_invariants_test.dart` |
| 120Hz motion & gesture continuity (zero neighbor jump on CardFlow delete/undo, 1:1 filtered drag, 2nd consecutive cross-group grid FLIP, Viewer top bar painted above transition shuttle, interruptible mid-pop/mid-open handoff, persistent source-slot occlusion, minimal reveal for partially clipped tiles, smooth multi-select exit, monotonic interactive blur decay, leak-free 1x pinch-dismiss, centered under-1x bounce, 2% touchdown jitter tolerance, smooth Viewer leading fade, boundary horizontal swipe retention) | `test/widgets/motion_invariants_test.dart` + `test/widgets/zoom_and_continuity_test.dart` + `test/widgets/motion_and_state_test.dart` |
| Suppressing a guard rule requires an inline exception with reason, future expiry date, and human approval: `// repo-guard-ignore: <rule> \| reason=<why> \| expires=<YYYY-MM-DD> \| approved-by=<name>` | `tool/repo_guard.dart` (`invalid_ignore_directive`, `expired_ignore_directive`) |

## Judgment Calls (Not Statically Enforced)

- Visual grammar and component precedence: `PrismUI` first, existing app tokens (`lib/ui/album_visual_tokens.dart`) second, `FlClash` third; external gallery references apply only to spring/reflow kinematics, never chrome.
- Optical centering (`CardFlowGeometry.stageCenterY`) and spring damping feel (`lib/ui/motion_physics.dart`) require visual/frame-by-frame review on device when tuned.
