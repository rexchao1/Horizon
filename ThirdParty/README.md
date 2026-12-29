# What Horizon takes from others

Horizon as a whole is **GPL-3.0** (see `../LICENSE`), because it adapts parts of Pocket XR for Mac.

| Project | Licence | What Horizon uses |
| --- | --- | --- |
| [Pocket XR for Mac](https://github.com/pocket-xr/pocket-xr-mac) `1231572` | GPL-3.0 | Adapted code: glasses control protocol, USB ids, motion prediction. Adapted know-how: virtual display and output window workarounds. Files that adapt its code say so at the top. |
| Pocket XR for Mac, the same commit; [Breezy Desktop](https://github.com/wheaney/breezy-desktop) `5775d63` | GPL-3.0 | **Ideas only** for curved monitors, written anew: curve strength as distance divided by radius (Pocket XR), neighbours on one shared circle (Breezy Desktop). |
| [one-xr](https://github.com/Skarian/one-xr) | MIT | Motion stream facts, and two seconds of its recorded stream as a test fixture (`Tests/HorizonCoreTests/Fixtures`). |
| [xr-tools](https://github.com/0xcaff/xr-tools), [xreal-one-cli](https://github.com/georgehorrell/xreal-one-cli), [xreal_one_driver](https://github.com/rohitsangwan01/xreal_one_driver) | MIT | Protocol facts (buttons, axes). |
| [xreal-spatial-desk](https://github.com/jerryfane/xreal-spatial-desk) | MIT | Facts only: the command that reads the factory calibration, and what its fields mean. |
| [xreal-sense](https://github.com/ruttydm/xreal-sense) `f7e5756`, [xreal-one-control-panel](https://github.com/GarfDev/xreal-one-control-panel), [xreal-deck](https://github.com/btolfa/xreal-deck) | MIT | Facts only: ids, ranges and units of the glasses' settings, and that they are busy after a change of their display. |
| [mtld3d](https://github.com/athei/mtld3d) | zlib | Facts only, from issue 1123: what keeps macOS from passing a picture straight to the screen, and how to ask it. |
| [Chromium](https://groups.google.com/a/chromium.org/g/graphics-dev/c/20qDm3ZD2f8), a developers' discussion | BSD-3-Clause | Facts only: what macOS does with a surface that is drawn into again without being handed over. |
| [PCSX2](https://github.com/PCSX2/pcsx2) `8f1524e` | GPL-3.0+ | Idea only: GPU work nobody sees, so that the GPU is awake for what matters. |
| [AR Workspace Manager for XREAL](https://github.com/dripster82/ar_workspace_manager_for_xreal) | PolyForm Noncommercial | **No code.** It was read, and its published findings informed design. Its licence cannot be combined with GPL-3.0 in one distributed app, so do not copy from it. |

Personal use is unrestricted. If Horizon is ever given to anyone else, its full source must be offered to them under GPL-3.0.
Selling it is allowed; keeping it closed is not, unless every adapted file is replaced or Pocket XR's authors agree otherwise.
