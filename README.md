# iPadOS 26.7.5 on iPad Pro (2nd gen)

A port of iPadOS 26 to the iPad Pro 2nd generation (A10X). Apple never shipped iPadOS 26 for this hardware; this brings it up from the iPadOS 26 firmware of the iPad Pro 3rd generation (A12X), converted for the A10X, with a tvOS 26 kernel from the Apple TV 4K (same chip family) and this iPad's own drivers and model files from iPadOS 17.

![iPad Pro 12.9" with iOS 26 home screen](.photos/IMG_5282.jpg) ![iPad Pro 12.9" with iOS 26 "about" page](.photos/IMG_5279.jpg)

## Supported devices

| Model     | Board | Name                              | Status |
|-----------|-------|-----------------------------------|--------|
| iPad7,2   | J121  | iPad Pro 12.9" (2nd gen) Cellular | tested |
| iPad7,1   | J120  | iPad Pro 12.9" (2nd gen) Wi‑Fi    | untested |
| iPad7,3   | J207  | iPad Pro 10.5" Wi‑Fi              | tested |
| iPad7,4   | J208  | iPad Pro 10.5" Cellular           | untested |

## What you need

- The iPad on **iPadOS 17.7.11 or 17.7.12** (builds `21H461`, `21H472`), **no passcode and no Touch ID** while installing.
- At least 18 GB free on the iPad.
- A Mac with **macOS 12 or newer** (Intel, or Apple Silicon with Rosetta), a Lightning cable.
- About 30 GB free on the Mac for the first install (Apple's firmware is downloaded once and kept in `deps/`).

## Usage

Double-click `run.tool`¹ and follow the prompts. The first run downloads what it needs from Apple and from the jailbreak tools' release pages (iPadOS 26.7.5 for the iPad Pro A12X: about 9.5 GB; parts of iPadOS 17.7.11 and 18.7.12; SSHRD_Script, gaster, palera1n), boots an SSH ramdisk, builds iPadOS 26 for your iPad on the Mac and installs it next to iPadOS 17. At the end it asks whether to remove iPadOS 17 (frees about 8 GB, but then any problem needs a full restore).

The port is tethered: to start iPadOS 26, put the iPad in DFU mode and run `run.tool` again (answer yes to "boot an already installed iPad"). Keep the folder: it holds your iPad's boot files (`boot_<ECID>/`).

¹ If Gatekeeper blocks it, `cd` to the folder and type `./run.tool`, or run `xattr -cr <the folder>` first.

## What works

Everything, as far as we know: display, touch, sound, Wi‑Fi, Bluetooth, USB, charging, Touch ID, cameras, App Store and Apple Account sign‑in, activation, jailbreak, and mobile data on the Cellular iPad.

Tethered; the Mac is needed to boot.

## How it is built

Nothing of Apple's is shipped. `artifacts/patchset/` holds only the differences between Apple's iPadOS 26.7.5 (iPad Pro A12X) files and this port's (`manifest.tsv`: one line per changed file, with both SHA‑256 values); the script applies them to the images it downloads with macOS's own `bspatch`, then checks every changed file.

```
run/
  run.tool                      the whole install/boot script
  artifacts/
    kernelcache.im4p            tvOS 26.6.1 Apple TV 4K kernel + this iPad's drivers (pre-built)
    AVE.im4p                    tvOS 26.6.1 video encoder firmware
    palera1n/                   palera1n's ramdisk, binpack and KPF with this port's fixes
    patchset/                   manifest.tsv, payload/ (patches), overlay.tar (+ .sha256): the system changes
    tools/                      iBootpatch2 (with the SSV-check patch), openra1n, pongoterm, aeadec, p2tool
    SHA256SUMS                  checked at every start
  src/                          sources of aeadec, p2tool and the patch set tools
  deps/                         downloads (created on first run)
  boot_<ECID>/                  your iPad's boot files (created on install)
```

## Credits

- [asdfugil (Nick Chan)](https://github.com/asdfugil): original iPad 6 iPadOS 18 install guide and tooling (`openra1n`, `iBootpatch2`, etc.)
- [verygenericname (Nathan)](https://github.com/verygenericname): [`SSHRD_Script`](https://github.com/verygenericname/SSHRD_Script)
- [palera1n Team](https://palera.in), [checkra1n Team](https://checkra.in): palera1n, pongoOS, pongoterm, KPF, etc.
- [turdus merula Team](https://sep.lol): `sep_racer`
- [crystall1nedev (Aeva Isabella Luna)](https://github.com/crystall1nedev): [SSV fork of iBootpatch2](https://github.com/crystall1nedev/ipad6-ipados18/tree/ssv-patch)
- [blacktop](https://github.com/blacktop): [ipsw](https://github.com/blacktop/ipsw), for Apple Encrypted Archives
- **Colin Percival**: the bsdiff format
