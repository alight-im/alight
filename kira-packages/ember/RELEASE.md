# 26.11.1

**Project:** Ember  
**Release week:** 2026-11-02 – 2026-11-08

## Highlights

- Corrected macOS native-chrome refraction to use the actual L-shaped toolbar/sidebar geometry supplied by KiraUI instead of a full-window rounded rectangle. The Metal displacement field is converted to a Core Image mask with verified vertical orientation, and the filter is applied to the native material container that directly owns the compositor `CABackdropLayer`. The macOS-only path keeps the existing portable renderer and the native blur material for unsupported surfaces.

- Ember's AppKit Metal window now supports a separate transparent native-glass host beneath the Metal UI. An optional macOS-only bridge generates an SDF-derived displacement map with Metal and supplies it to the compositor's backdrop blur and displacement filter; opaque content and non-macOS backends retain the existing graphics path.

Updated Ember's native graphics integrations and added support for drawing a render pass into a defined area of its color attachment.

## Added

- A native macOS unified-window `nativeBackdrop` option. The standalone Metal host now places a genuine AppKit `NSVisualEffectView` behind a transparent CAMetalLayer, enabling document UIs to cut holes for desktop/wallpaper-blurred navigation chrome without changing the content's opacity or intercepting input. Other backends keep their existing rendering behavior.
- Unified windows now use `NSVisualEffectMaterialTitlebar` for the underlying **whole-window** native backdrop, avoiding Sidebar material in the toolbar above the sidebar. The sidebar-only darkened translucency begins beneath the toolbar and is controlled by KiraUI's native compositing, while the rail and the complete top toolbar share the same clear material.
- Corrected the Objective-C `initWithFrame:` return ABI for AppKit and UIKit views (CGRect argument, object-pointer result) and sized the native macOS blur surface from safely marshaled window content bounds. Added an optional host-material/opacity/viewport diagnostic via `KIRA_METAL_BACKDROP_PROBE=1`, validated in real AppKit windows. GPU raw framebuffer readback and macOS Screen Recording access are separate verification paths, not prerequisites for the live material.
- `RenderPassDescriptor.drawArea`, which offsets and clips a pass's viewport and scissors inside a color attachment; the attachment clear still covers its full area.
- `NativeLibs/Vulkan/vulkan.klffi` bindings for the Vulkan backend.

## Changed

- Updated Vulkan, Dawn, and Metal backend paths and their interop definitions to use the current native interfaces.
- Fixed Metal offscreen depth rendering: public depth texture formats now allocate `Depth32Float` rather than accidentally falling back to BGRA8; a texture render pass uses its explicit registered depth attachment, not the swapchain-sized context depth; and an offscreen depth-stencil state is created lazily if no swapchain depth was attached. Verified via the Project Matter NextEditor native Metal pixel test checking that the floor's upward-facing surface wins depth and receives actual cast shadows.

## Known limitations

- No new cross-platform graphics build or rendering test results are recorded for this release preparation; these changes are not claimed as validated across all backends.
