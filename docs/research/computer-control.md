# Computer control on macOS: engineering reference

Researched 2026-12-31 on Linux. **No code in this file has been compiled or run on a Mac.** Signatures come from Apple's documentation unless marked otherwise.

How to read the marks:

- No mark: read in the linked primary source (Apple, OpenAI, Anthropic, Google) or in the linked source code.
- **REPORTED**: a third party measured or claims it; not confirmed by the vendor.
- **UNVERIFIED**: general knowledge or inference, no source read. Test it on a Mac before relying on it.
- **DESIGN**: our own recommendation or target, not a fact about the platform.

Contents: [0 Summary](#0-the-ten-constraints-that-shape-the-design) · [1 Skydive](#1-openai-skydive-facts-numbers-weaknesses) · [2 Accessibility and input](#2-accessibility-and-input) · [3 Capture and OCR](#3-screencapturekit-and-on-device-ocr) · [4 Speech](#4-speech) · [5 Concurrency and energy](#5-swift-62-concurrency-and-energy) · [6 Model APIs](#6-model-side-computer-use-apis) · [7 Panels and notch](#7-panels-notch-and-overlays) · [8 Shortcuts and stop](#8-global-shortcut-and-stop) · [9 Current code](#9-current-aster-code-keep-port-replace) · [10 The four layers](#10-recommended-design-the-four-layers) · [11 Benchmark protocol](#11-benchmark-protocol) · [12 Test-on-a-Mac list](#12-things-to-test-first-on-a-real-mac)

---

## 0. The ten constraints that shape the design

1. **276 ms is a visual number.** It is OpenAI's mean time from "new pixels appear" to "click lands" on a jumping target, read from a scoreboard in their launch video. It is not speech-to-action, and not task time. Compare like with like (section 11).
2. **"100x faster" cannot be claimed against that number.** 276 ms / 100 = 2.8 ms, less than one 60 Hz frame (16.7 ms). What we can win by a large factor is *work that needs no model*: a typed "new tab" can be one Accessibility call.
3. **macOS 27.3 splits the Accessibility permission.** Controlling other apps moves to "System & App Protection Override", which can be granted **per target app**. Every AX call must cope with "allowed for some apps only".
4. **AX calls to other processes are safe off the main thread in practice; AX calls to our own process are not.** Never let an AX query resolve to our own pid off main: it crashes.
5. **One AX call = one round trip served by the target app's main thread.** Batch attributes, bound every call with a timeout, never walk a whole tree without a node and time budget.
6. **A success code from AX is not proof.** Read back. In Electron even the read-back can lie.
7. **Every ScreenCaptureKit capture path on macOS 15+ raises a consent alert** that steals focus the first time. Trigger it in onboarding.
8. **No App Sandbox.** Ship with Developer ID and notarization, outside the Mac App Store.
9. **Typing with unicode events carries at most 20 UTF-16 units per event** and ignores the user's modifier state only if you clear the flags.
10. **The current code sleeps 454 ms on every click** (8 x 18 ms pointer travel + 90 ms + 220 ms) before the next screenshot and model call even start. Removing fixed sleeps is a guaranteed gain.

---

## 1. OpenAI Skydive: facts, numbers, weaknesses

Primary sources: [launch post](https://openai.com/index/meet-skydive/) · [system card, Skydive appendix](https://deploymentsafety.openai.com/gpt-6-1-terra/skydive) · [Help Center](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows) · [evaluation video](https://player.vimeo.com/video/1255220650?h=bb4965e9e1) (embedded in the post).

### 1.1 Where the 276 ms comes from

The text of the post gives **ratios only**: "we tested how quickly the model can see new information and click based on what it sees", 17x faster on Default and 26x on Fastest, compared with the same model in existing ChatGPT computer use (GPT-6.1 Terra, Fast tier). The system card has no latency number.

The milliseconds are on the final scoreboard of the 62-second evaluation video. I did not watch the video; two independent readings agree ([sushans.dev](https://sushans.dev/skydive), [opendive performance notes](https://raw.githubusercontent.com/wenfengwang/opendive/main/docs/research/performance.md)):

| Configuration | Hits in 60 s | Mean latency |
|---|---:|---:|
| ChatGPT computer use (Terra, Fast tier) | 12 | 4,656 ms |
| Skydive Default | 210 | **276 ms** |
| Skydive Fastest (Pro 500 only) | 322 | **178 ms** |

**Definition:** one target on a 16x16 grid. When it is hit it jumps to another cell. Latency = mean time between the new target appearing and the click landing on it. The numbers are consistent with a closed loop: 210 x 276 ms = 58.0 s and 322 x 178 ms = 57.3 s of the 60 s.

**Not published:** misses, median, p95, hardware, network distance, pointer speed setting, accuracy. **No speech-to-action number was published by OpenAI.**

Human reference: an OpenAI engineer ran the Human Benchmark reaction test with it at a mean of 216 ms, against a human median of 273 ms ([post](https://x.com/juberti/status/2132629321743581617)).

### 1.2 Other numbers

| Claim | Value | Status |
|---|---|---|
| OSWorld 2.1 task time | about 2 min per task versus about 11 min before; "accuracy was similar"; no accuracy value given | OpenAI post |
| Quality of OSWorld 2.1 | defects found in 36 of 50 sampled tasks | [Epoch AI](https://epoch.ai/benchmarks/osworld-2-1/review), via opendive notes |
| Visual change to first action, Default, real use | up to 500 ms, 3 to 5 visual updates/s | REPORTED, one tester |
| LiveKit "Sky": screen change to click | 176 ms (33 transport + 110 model + 30 click) | REPORTED, [own measurement](https://github.com/livekit/skydive-demo) |
| LiveKit: simple command, end of speech to action | 0.36 s p50 with a no-model router | REPORTED, same |
| LiveKit: general request, end of speech to first action | 0.98 to 1.05 s p50 | REPORTED, same |
| Freefall: talk key released to typing / click | 1.23 s / 1.68 s | REPORTED, [repo](https://github.com/walidboulanouar/freefall) |
| Nexting open-skydive: local short command, end of speech to hit | 630 ms with 340 ms endpointing; 173 ms with 120 ms endpointing, but that fired early in 2 of 2 runs with a 220 to 300 ms pause | REPORTED, [repo](https://github.com/Nexting-ai/open-skydive) |
| Screenshot loops (Codex, Claude Code) | about 11.9 s per target | REPORTED, same |

### 1.3 How it works

Official: GPT-6.1 Terra, live video of the whole desktop plus native audio, a fast synchronous safety probe followed by a slower reasoning reviewer; it "pauses a few seconds" before sending a message or permanently deleting files; user input has priority over agent input.

REPORTED ([reverse engineering notes](https://github.com/TKasperczyk/jarvis-arc/tree/main/skydive-research)): unsandboxed arm64 app, macOS 26+; ScreenCaptureKit to VideoToolbox H.264 to WebRTC, 30 fps cap; actions come back on a data channel as **text lines** (`move X,Y`, `click`, `text …`, `hotkey …`, `wait …`, `inspect`) executed one by one; pointer speed is 2,600 or 5,200 points/s, or teleport in Fast; stale commands are dropped; on human input it cancels pending commands, releases held keys and buttons and reports a "nack"; the AX tree is read only on request.

Product facts (Help Center): macOS 26 or later; default shortcut Control+Space; Esc twice within 1 second stops; billed per second including silence (50 credits/min Default, 500 Fastest); no public API; not for Pro in EEA/UK/CH.

### 1.4 Weaknesses reviewers report, and what we do instead

Main corpus: [damex.digital review of 35 videos](https://damex.digital/blog/openai-skydive-review/), plus individual reviews. All REPORTED.

| Weakness | Our answer (DESIGN) |
|---|---|
| Silent stall of about 3 minutes in a Keynote drag | Every step has a deadline and a postcondition; a failed step shows in the UI within 1 s |
| Misclicks deleted audio in a timeline and blew out a photo | Act on elements, not pixels; re-read the target immediately before acting; offer Cmd-Z after a wrong step |
| Quota burns while listening in silence; price flagged in 68.8% of videos | Listening and layers 0 and 1 are local and free; the model is called only when they do not match |
| Whole multi-monitor desktop is streamed; no way to hide an app | Text snapshot of **one window** by default; blocked-apps list; pixels only on fallback |
| Reconnecting lost all context | Session state lives on the Mac; the model connection can be dropped at any time |
| Opened an old app through Spotlight instead of switching to the open window | `NSRunningApplication` and the window list are checked before launching anything |
| Nudging the mouse pauses it, but queued actions can continue (OpenAI's help page says so too) | Generation token: user input invalidates all queued steps before the next post |
| No spoken replies | Optional local `AVSpeechSynthesizer` |
| Weak recognition for non-native speakers | On-device recognizer for the user's language plus contextual words (4.1) |
| Needs macOS 26 | macOS 14 with reduced speech features |

---

## 2. Accessibility and input

### 2.1 Permissions

| Capability | Check | Request | Notes |
|---|---|---|---|
| Control other apps (AX) | `AXIsProcessTrusted()` | `AXIsProcessTrustedWithOptions(_:)` with the prompt key | Prompt is asynchronous; the return value is the state *now* |
| Post events | `CGPreflightPostEventAccess()` | `CGRequestPostEventAccess()` | macOS 10.15+ |
| Listen to events (tap) | `CGPreflightListenEventAccess()` | `CGRequestListenEventAccess()` | Input Monitoring; the app only appears in the list after requesting |
| Screen capture | `CGPreflightScreenCaptureAccess()` | `CGRequestScreenCaptureAccess()` | App must relaunch after the grant ([Apple sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)) |

Swift 6 pitfall: `kAXTrustedCheckOptionPrompt` is imported as a mutable global and fails strict concurrency. Use the literal, or import with `@preconcurrency` ([example](https://github.com/nikitabobko/aerospace/blob/0f0fc0e36e61f3a39a834c2073cb17fad24ad5f7/Sources/AppBundle/util/axTrustedCheckOptionPrompt.swift)).

```swift
_ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
```

**macOS 27 changes. Read before designing onboarding.** ([Apple news](https://developer.apple.com/news/?id=oqng0zjk), [27.3 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes))

- 27.0: the Settings pane is called "Device Control and Data Access"; the MDM PPPC Accessibility key is deprecated in favour of the declarative `com.apple.configuration.app.settings`.
- 27.3 (beta as of November 2026): two separate permissions. **System & App Protection Override** is for apps that control other apps; it can be limited to selected target apps, can be "ask every time", and shows an indicator while active. **Accessibility** is reserved for assistive technologies, with an entitlement that can be requested. Existing grants stay valid.
- Apple says apps must handle access to a limited set of apps gracefully. So: a denied app is a normal state ("Aster can't control Xcode. Allow it in Settings"), not a global error. Which AX error a non-granted target returns is UNVERIFIED; treat `.apiDisabled` and `.cannotComplete` on first contact as "possibly not granted".
- **Managed Macs:** Microsoft's note for its own agent says that from 27.3 access granted through MDM can again not be switched off by the user ([Purview](https://learn.microsoft.com/en-us/purview/endpoint-dlp-macos-27-changes)). MDM can pre-approve device control, but not Screen Recording, which the user must allow (UNVERIFIED for 27.x). One more reason to keep layers 0 to 2 free of capture.
- The deep link `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles` no longer works in 27.3. Do not build onboarding around a single hard-coded deep link; fall back to opening System Settings.

Development pitfall: TCC identifies the signed binary. Ad-hoc signed builds lose the grant on every rebuild; sign development builds with a stable identity. Reset with `tccutil reset Accessibility <bundle id>`.

**Sandbox:** `CGEvent.post` does nothing in an App Sandbox app, with no error ([REPORTED](https://www.quicopy.com/blog/macos-sandbox-keyboard-shortcuts)), and a sandboxed app cannot control other apps through AX. Ship non-sandboxed, hardened runtime, Developer ID, notarized.

### 2.2 AX functions

Index: [AXUIElement.h](https://developer.apple.com/documentation/applicationservices/axuielement_h).

```swift
func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement
func AXUIElementCreateSystemWide() -> AXUIElement
func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ attribute: CFString,
                                   _ value: UnsafeMutablePointer<CFTypeRef?>) -> AXError
func AXUIElementCopyMultipleAttributeValues(_ element: AXUIElement, _ attributes: CFArray,
                                   _ options: AXCopyMultipleAttributeOptions,
                                   _ values: UnsafeMutablePointer<CFArray?>) -> AXError
func AXUIElementCopyAttributeValues(_ element: AXUIElement, _ attribute: CFString,
                                   _ index: CFIndex, _ maxValues: CFIndex,
                                   _ values: UnsafeMutablePointer<CFArray?>) -> AXError   // slice of a long array
func AXUIElementGetAttributeValueCount(_ element: AXUIElement, _ attribute: CFString,
                                   _ count: UnsafeMutablePointer<CFIndex>) -> AXError
func AXUIElementSetAttributeValue(_ element: AXUIElement, _ attribute: CFString, _ value: CFTypeRef) -> AXError
func AXUIElementIsAttributeSettable(_ element: AXUIElement, _ attribute: CFString,
                                   _ settable: UnsafeMutablePointer<DarwinBoolean>) -> AXError
func AXUIElementCopyActionNames(_ element: AXUIElement, _ names: UnsafeMutablePointer<CFArray?>) -> AXError
func AXUIElementPerformAction(_ element: AXUIElement, _ action: CFString) -> AXError
func AXUIElementCopyElementAtPosition(_ application: AXUIElement, _ x: Float, _ y: Float,
                                   _ element: UnsafeMutablePointer<AXUIElement?>) -> AXError  // top-left origin
func AXUIElementGetPid(_ element: AXUIElement, _ pid: UnsafeMutablePointer<pid_t>) -> AXError
func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ timeoutInSeconds: Float) -> AXError
```

Documented behaviour that matters:

- With options `[]`, an attribute the element does not have comes back **in its position** as `CFNull` or as an `AXValue` of type `.axError`. The call itself still returns success.
- A timeout set on the system-wide element applies to the whole process; on any other element it applies **only to that object instance**, not to equal ones and not to its children. `0` means "back to default", so never pass 0 when clamping.
- `AXUIElementPerformAction` can return `.cannotComplete` although the action succeeded, for example when it opened a modal dialog. Verify; do not blindly repeat.
- AX coordinates are global points with a **top-left** origin (AppKit uses bottom-left).

Default timeout when none is set is about 6 s (REPORTED, comment in [cua responsiveness.rs](https://github.com/trycua/cua/blob/e05aaa93215210241875eedfdf1489e7f14d8234/libs/cua-driver/rust/crates/platform-macos/src/ax/responsiveness.rs)). A blocked AX call cannot be cancelled, so the timeout is the only brake.

**DESIGN timeouts:** 0.25 s for reads, 1.0 s for actions, minimum 0.05 s. Set the process-wide default once on the system-wide element and override on individual elements for actions.

### 2.3 Batched read and snapshot walker

Batching is the main lever. REPORTED measurements:

| Case | One call per attribute | Batched |
|---|---:|---:|
| Finder list, 1,000 files ([oh-my-pi #15275](https://github.com/can1357/oh-my-pi/pull/15275), M4 Max) | 2,608 ms (6,403 messages) | 822 ms (1,603 messages) |
| Chrome, long Wikipedia table (same) | 106 ms | 50 ms |
| System Settings (same) | 1,097 ms | 650 ms |
| 6 attributes, one element ([d-shift](https://github.com/Kylejeong2/d-shift/pull/7)) | 4.1 to 22 ms | 0.65 to 0.87 ms |
| Small app walk, idle ([cua #6878](https://github.com/trycua/cua/pull/6878)) | 47 to 51 ms | 16 to 19 ms |

Reading the Finder row honestly: even batched, 1,000 rows cost 0.8 s. **Batching alone is not enough; prune.**

```swift
import ApplicationServices

/// AXUIElement is an immutable CF token but has no Sendable annotation.
struct AXRef: @unchecked Sendable, Hashable {
    let raw: AXUIElement
    static func == (a: AXRef, b: AXRef) -> Bool { CFEqual(a.raw, b.raw) }   // handles are new on every read
    func hash(into h: inout Hasher) { h.combine(CFHash(raw)) }
}

enum AXRead { case value(CFTypeRef), absent, failed(AXError) }   // unknown is not the same as absent

func axBatch(_ el: AXUIElement, _ names: [String]) -> [AXRead] {
    var out: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
    // Busy or hung app: everything is unknown. Do NOT retry attribute by attribute, each would wait the timeout.
    guard err == .success, let vals = out as [AnyObject]?, vals.count == names.count else {
        return names.map { _ in .failed(err == .success ? .failure : err) }
    }
    return vals.map { v in
        if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError {
            var e = AXError.success
            AXValueGetValue(v as! AXValue, .axError, &e)
            return (e == .noValue || e == .attributeUnsupported) ? .absent : .failed(e)
        }
        return v is NSNull ? .absent : .value(v)
    }
}

func axRect(_ p: CFTypeRef, _ s: CFTypeRef) -> CGRect? {
    guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
    return CGRect(origin: pt, size: sz)
}
```

Decoding pattern adapted from [Freefall AX.swift](https://github.com/walidboulanouar/freefall/blob/fa158a33c32015ba89e0bc81e23e38678ca09824/app/Sources/FreefallClient/AX.swift) (MIT; keep the notice if you copy code). It also falls back to single reads when the batch fails for a reason other than `.cannotComplete`; add that if a real app needs it.

Walker rules (DESIGN):

1. First batch per node: `AXRole, AXSubrole, AXTitle, AXDescription, AXIdentifier, AXEnabled, AXFocused, AXPosition, AXSize, AXChildren`. Including children makes it **one call per node**.
2. Read `AXValue` in a **second** call, only for roles whose value matters, and only once the subrole is known not to be `AXSecureTextField`. If the subrole read *failed*, treat the field as secure. Another shipping app had to fix exactly this leak ([orca #42815](https://github.com/stablyai/orca/issues/42815)).
3. For `AXTable`, `AXOutline`, `AXList`: use `kAXVisibleRowsAttribute` or `kAXVisibleChildrenAttribute` when present; otherwise take a slice with `AXUIElementCopyAttributeValues`. Skip `AXColumn`: it duplicates the rows.
4. Drop subtrees whose frame does not intersect the window's visible rect. Do not descend into closed menus.
5. Budget: 1,500 nodes and 150 ms per snapshot, breadth-first, so a cut-off tree is still useful. Mark it `truncated`.
6. Start from the focused window. `AXWindows` can be empty for windows on another Space; also try `AXMainWindow`, `AXFocusedWindow`, and the focused element's `AXWindow`.
7. Cache by window; invalidate on AX notifications (2.5), not on a timer.
8. Strip bidirectional control characters (U+200E, U+200F, U+202A to U+202E, U+2066 to U+2069) before comparing labels.

Walks run on the *target app's* main thread. An aggressive walker makes other apps stutter ([screenpipe #5131](https://github.com/screenpipe/screenpipe/issues/5131), REPORTED). Never poll trees in the background; snapshot when a command starts.

### 2.4 Threading rules

Apple's documentation does not state a threading rule. An old forum answer relays "main thread only" ([StackOverflow](https://stackoverflow.com/questions/64435187)). Shipping apps do otherwise for *foreign* processes ([alt-tab-macos](https://github.com/lwouis/alt-tab-macos/blob/88e404ca37221a95e5f673a865eed5a96dd0df40/src/macos/api-wrappers/AXUIElement.swift#L66-L105), [cua main_thread.rs](https://github.com/trycua/cua/blob/e05aaa93215210241875eedfdf1489e7f14d8234/libs/cua-driver/rust/crates/platform-macos/src/ax/main_thread.rs)), because those calls are Mach messages.

| Call | Where |
|---|---|
| Any call on an element of another process | Off main, one serial lane per target pid |
| Any call on an element of **our own** pid | **Main thread only.** It runs our AppKit/SwiftUI accessibility code on the calling thread and traps in `dispatch_assert_queue` |
| System-wide `AXFocusedApplication`, `AXFocusedUIElement`, hit test | They can resolve to our own app. Prefer `NSWorkspace.shared.frontmostApplication` and an application element; otherwise main only |
| AXObserver callbacks | On the thread whose run loop holds the source. Use a dedicated thread |
| `IsSecureEventInputEnabled`, `TIS*` keyboard layout calls | Main. Carbon marks the first as not thread safe ([cua diagnostics.rs](https://github.com/trycua/cua/blob/df7e742ad1e9110cfe0e176da13aa8c9af76c724/libs/cua-driver/rust/crates/platform-macos/src/input/diagnostics.rs)) |

Practical rule: the lane factory refuses `getpid()`. Aster's own UI is driven through its own model, never through AX.

### 2.5 Waiting on state instead of sleeping

```swift
func AXObserverCreate(_ application: pid_t, _ callback: AXObserverCallback,
                      _ outObserver: UnsafeMutablePointer<AXObserver?>) -> AXError
func AXObserverAddNotification(_ observer: AXObserver, _ element: AXUIElement,
                               _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) -> AXError
func AXObserverRemoveNotification(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString) -> AXError
func AXObserverGetRunLoopSource(_ observer: AXObserver) -> CFRunLoopSource
typealias AXObserverCallback = (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> Void
```

- Register on the **application element**: focused element changed, focused window changed, window created, sheet created, value changed, title changed. The system-wide element does not support notifications.
- Not delivered to an application-level observer, so register on the element itself: table row and selection changes, menu item selected, created, moved, resized, layout changed ([xa11y quirks](https://github.com/xa11y/xa11y/blob/09c499f5dddd8252d8882b6af58b744eed706fe3/docs/site/src/content/docs/explanation/accessibility-quirks.mdx), REPORTED).
- Accept `.notificationAlreadyRegistered` as success. Skip our own pid.
- Tear down in this order, on the observer thread: remove notifications, remove the run loop source, then release the `refcon`.
- Add the source to `.commonModes` or run the private thread in the mode you added it to; a mismatch means silence.

```swift
final class AXObserverThread: Thread {
    private let ready = DispatchSemaphore(value: 0)
    private(set) var loop: CFRunLoop!
    override func main() {
        loop = CFRunLoopGetCurrent()
        let keepAlive = Port()                             // an empty run loop returns at once
        RunLoop.current.add(keepAlive, forMode: .default)
        ready.signal()
        while !isCancelled { CFRunLoopRunInMode(.defaultMode, 1e9, false) }   // blocks, no polling
    }
    func startAndWait() { name = "aster.ax.observer"; qualityOfService = .userInitiated; start(); ready.wait() }
    func perform(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, block); CFRunLoopWakeUp(loop)
    }
    func shutdown() { cancel(); CFRunLoopStop(loop) }
}
```

**Settle policy** (values from [Freefall AXWatcher.swift](https://github.com/walidboulanouar/freefall/blob/fa158a33c32015ba89e0bc81e23e38678ca09824/app/Sources/FreefallClient/AXWatcher.swift)): after an action, wait for the first notification, then 50 ms of quiet; if a sheet or window was created, at least 250 ms from its creation; give up after 350 ms. Better still (DESIGN): each step declares its **postcondition** ("menu open", "field value = X", "window titled Y"), check it immediately, then on every notification, then at the deadline. Many steps then need no wait at all.

### 2.6 Acting

| Goal | Do | Pitfalls |
|---|---|---|
| Press a button, link, menu item | `AXUIElementPerformAction(el, kAXPressAction as CFString)` if listed in the action names | Some AppKit controls return an error **after** performing it; re-read before repeating or a second press un-toggles (REPORTED) |
| Toggle on/off | Read `AXValue`, press only if different, read back | There is no toggle action |
| Set text | `AXSetValue` via `kAXValueAttribute` if settable, read back | Replaces everything; see the Electron and Catalyst rows below |
| Insert at the cursor | set `kAXSelectedTextAttribute` | Same |
| Select a row | set `kAXSelectedRowsAttribute = [row]` on the table, else `kAXSelectedAttribute` on the row; read back that only that row is selected | `AXPress` does nothing on most rows |
| Select a list item (Finder icons) | set `kAXSelectedChildrenAttribute` on the list | |
| Context menu | `kAXShowMenuAction` | Then wait for the menu to appear |
| Slider, stepper | set value, read back; else `kAXIncrementAction` / `kAXDecrementAction` | Qt spin boxes report success and do not change (REPORTED) |
| Scroll into view | `"AXScrollToVisible"` only if advertised | |
| Raise a window | `kAXRaiseAction` on the window plus `NSRunningApplication.activate` | |

Where AX writes cannot be trusted (REPORTED, [cua MACOS.md](https://github.com/trycua/cua/blob/e05aaa93215210241875eedfdf1489e7f14d8234/libs/cua-driver/rust/Skills/cua-driver/MACOS.md)):

- **Electron** stores the written `AXValue` and returns it on read-back while the page never changes. A read-back "confirms" falsely.
- **Catalyst** ignores AX text writes. **AccessKit** apps (egui and others) return success for set-value and ignore it.
- For these: focus the field, then type with events, then verify through something other than the same attribute (page text elsewhere, a small OCR crop), or report "not verified".

Label quirks: Chromium returns an empty `AXTitle` for text leaves (use `AXValue` for `AXStaticText`, `AXDescription` for the rest). Inline SwiftUI links can report disabled with no actions and still be clickable. Roles are open strings; do not model them as a closed enum.

**Menu bar.** Application element, `kAXMenuBarAttribute`, then `AXMenuBarItem` children, `AXMenu`, `AXMenuItem`. A leaf can be pressed **without opening its parents** ([Freefall MenuPath.swift](https://github.com/walidboulanouar/freefall/blob/fa158a33c32015ba89e0bc81e23e38678ca09824/app/Sources/FreefallClient/MenuPath.swift)). This makes menus the best local reflex: every app exposes them, already labelled in the user's language.

- Cost (REPORTED, macOS 27.0, [sill](https://github.com/saffsanity/sill/blob/68619031d8987727f9a87b95219e28fc653e9395/docs/menu-bar-plan.md)): first menu bar read per app 15 to 50 ms, later 0.04 to 1.5 ms; one menu batched 4 to 19 ms for 24 to 88 items; Blender about 290 ms.
- Require exactly one title match and `enabled`. Never guess between duplicates.
- Reading a closed menu runs the app's own menu code and can freeze it (Chrome's Share submenu). Read top-level titles eagerly, one menu lazily, and never the whole bar recursively.
- Shortcuts are on the items: [`kAXMenuItemCmdCharAttribute`](https://developer.apple.com/documentation/applicationservices/kaxmenuitemcmdcharattribute), [`kAXMenuItemCmdModifiersAttribute`](https://developer.apple.com/documentation/applicationservices/kaxmenuitemcmdmodifiersattribute).

**Electron and Chromium trees are off until asked for.**

| Family | Detect | Turn on |
|---|---|---|
| Electron | `Contents/Frameworks/Electron Framework.framework` in the bundle | Set `"AXManualAccessibility"` = true on the **application** element ([Electron docs](https://www.electronjs.org/docs/latest/tutorial/accessibility)); some versions wrongly return attributeUnsupported ([#37465](https://github.com/electron/electron/issues/37465)), so check the tree, not the code |
| Chrome family | bundle id | Reading the application element's `AXRole` turns on basic mode. `"AXEnhancedUserInterface"` = true turns on the full tree after a **2 s debounce that restarts on every request** ([source](https://chromium.googlesource.com/chromium/src/+/main/chrome/browser/chrome_browser_application_mac.mm)) |
| Safari, native apps | | Nothing to do |

- Read first, set only if off, once per process lifetime (key by pid plus launch date), and restore on quit.
- Chrome may answer "refused" and still turn on; do not re-send within 3 s, wait up to 4 s for a page tree ([cua enablement.rs](https://github.com/trycua/cua/blob/e05aaa93215210241875eedfdf1489e7f14d8234/libs/cua-driver/rust/crates/platform-macos/src/ax/enablement.rs), REPORTED). Do this when the app becomes frontmost, not when the user gives a command.
- `AXEnhancedUserInterface` changes window animation and sizing behaviour for that app; never set it on non-Chromium apps. It also costs the browser CPU, so restoring matters.

### 2.7 Posting events

```swift
CGEvent(mouseEventSource: CGEventSource?, mouseType: CGEventType, mouseCursorPosition: CGPoint, mouseButton: CGMouseButton)   // init?
CGEvent(keyboardEventSource: CGEventSource?, virtualKey: CGKeyCode, keyDown: Bool)                                             // init?
CGEvent(scrollWheelEvent2Source: CGEventSource?, units: CGScrollEventUnit, wheelCount: UInt32, wheel1: Int32, wheel2: Int32, wheel3: Int32)  // init?
func post(tap: CGEventTapLocation)            // .cghidEventTap moves the real pointer
func postToPid(_ pid: pid_t)                  // real pointer stays where it is
func keyboardSetUnicodeString(stringLength: Int, unicodeString: UnsafePointer<UniChar>?)
```

```swift
final class EventPoster {
    static let tag: Int64 = 0x4153544552                       // "ASTER", same tag the current code uses
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .privateState)          // user's held keys do not leak into our events
        s?.userData = EventPoster.tag
        s?.localEventsSuppressionInterval = 0                  // do not mute the user's mouse after our events
        return s
    }()

    private func send(_ e: CGEvent, flags: CGEventFlags = []) {
        e.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        e.flags = flags                                        // always explicit, also when empty
        e.post(tap: .cghidEventTap)
    }

    func click(_ p: CGPoint, count: Int = 1, flags: CGEventFlags = []) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left).map { send($0) }
        for n in 1...count {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
                e.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                send(e, flags: flags)
            }
        }
    }

    /// At most 20 UTF-16 units per event, never splitting a surrogate pair.
    func type(_ text: String, stillAllowed: () -> Bool) {
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                chunk.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                send(e)
            }
            chunk.removeAll(keepingCapacity: true)
        }
        for ch in text {
            let u = Array(ch.utf16)
            if chunk.count + u.count > 20 { flush(); guard stillAllowed() else { return } }
            if u.count > 20 { continue }                       // pathological cluster: handle by paste instead
            chunk += u
        }
        if stillAllowed() { flush() }
    }
}
```

- The 20-unit limit is undocumented but long observed ([StackOverflow](https://stackoverflow.com/questions/48158421)). Apple only warns that frameworks may ignore the string.
- Send Return and Tab as real keys (36, 48), not as characters.
- **Shortcuts must follow the keyboard layout.** Key code 0 is "a" on QWERTY and "q" on AZERTY. Resolve with `UCKeyTranslate` over the current layout, cache it, refresh on `kTISNotifySelectedKeyboardInputSourceChanged`. The Spanish ISO layout keeps letters in place but moves punctuation such as `/`, `[` and `-`.
- Scroll: set `event.location` to the target point; `.pixel` units for exact distances, `.line` for app-like steps.
- Always release: `defer` mouse-up and modifier-up, also on cancel.
- **Pasting is not a free shortcut for typing:** it overwrites the clipboard and shows up in clipboard managers. If used for long text, save and restore the pasteboard and mark the item transient (UNVERIFIED which managers honour it).
- `postToPid` skips the window server's hit test: set fields with raw values 91 and 92 (window under pointer) to the target window id, or AppKit cannot route the click. Attach characters 0x0D and 0x09 to Return and Tab for browsers. Canvas apps and games ignore per-process events. Do not use the private `SLEventPostToPid`. (REPORTED, [EventPoster.swift](https://github.com/walidboulanouar/freefall/blob/fa158a33c32015ba89e0bc81e23e38678ca09824/app/Sources/FreefallClient/EventPoster.swift))
- 27.3 beta notes list a bug where events posted through CoreGraphics did not show the activity indicator properly; expect that indicator to appear during runs.

### 2.8 The user always wins

Detect real input with a **listen-only** tap and ignore events carrying our tag.

```swift
// Create on a dedicated run loop thread, so a busy main thread cannot get the tap disabled.
let mask: CGEventMask = [CGEventType.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                         .mouseMoved, .leftMouseDragged, .scrollWheel].reduce(0) { $0 | (1 << $1.rawValue) }
let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                            eventsOfInterest: mask, callback: { _, type, event, ref in
    let me = Unmanaged<UserInputTap>.fromOpaque(ref!).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { me.reenable() }
    else if event.getIntegerValueField(.eventSourceUserData) != EventPoster.tag { me.userInput(type, event) }
    return Unmanaged.passUnretained(event)
}, userInfo: Unmanaged.passUnretained(owner).toOpaque())
```

- Without permission macOS can return a tap that is permanently disabled. Check `CGEvent.tapIsEnabled(tap:)` after enabling; if false, treat it as "no tap" and **do not run pointer automation**.
- Install the tap only while a run is active and remove it afterwards. Nothing listens at rest.
- On user input: bump the generation token, drop queued steps, release held buttons and modifiers, show "Paused, you took over". Ignore pointer jitter below about 6 pt within 100 ms (DESIGN).
- A remapper (Karabiner) re-emits events and may drop the tag; ignore input for 50 to 100 ms after our own post only for pointer *moves*, never for key presses or clicks (DESIGN).

**Secure input.** `IsSecureEventInputEnabled()` (Carbon, session-wide): while a password field has focus or Terminal's Secure Keyboard Entry is on, taps receive **no key events**, so Esc is not heard. Mouse events still arrive. There is no notification for changes ([openlogi](https://github.com/aprilnea/openlogi/blob/718a55ee2ae58e29390be9b948620922463bbc3d/crates/openlogi-hook/src/macos/secure_input.rs), REPORTED). Check it before every typing step: if on, stop keyboard steps, say why, keep mouse and AX press available. Never read, type into, or send the value of a secure field.

---

## 3. ScreenCaptureKit and on-device OCR

### 3.1 Which API

| Need | API | Availability |
|---|---|---|
| One picture | `SCScreenshotManager.captureImage(contentFilter:configuration:) async throws -> CGImage` | macOS 14 |
| One buffer (no CGImage conversion) | `captureSampleBuffer(contentFilter:configuration:)` | macOS 14 |
| A screen rectangle | [`captureImage(in: CGRect)`](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager/captureimage(in:completionhandler:)) | macOS 15.2 |
| SDR and HDR together | `captureScreenshot(contentFilter:configuration: SCScreenshotConfiguration)` | macOS 26 |
| Continuous | `SCStream` + `SCStreamOutput` | macOS 12.3 |

Latency and cost, all REPORTED:

| Measurement | Value | Source |
|---|---|---|
| `captureImage` 1080p | 20 to 50 ms | [screencapturekit-rs](https://github.com/doom-fish/screencapturekit-rs/blob/27b09df700ec55a668391b485aed2de56a95cb54/docs/BENCHMARKS.md) |
| `captureSampleBuffer` 1080p | 15 to 40 ms | same |
| Fresh snapshot p95 while a stream also ran (VM, 1024x768) | 48 to 53 ms | [screenpipe](https://github.com/screenpipe/screenpipe/blob/f3f093a48af4357901c6f2f16b004c8cddf281bf/docs/pr-assets/screenshot-frame-rate/README.md) |
| Stream setup to first frame | 172 to 250 ms | same |
| Capture process CPU, 2 fps versus 24 fps | 9.9% versus 10.6% of a core (JPEG at 4/s included) | same |

**Decision (DESIGN):**

- Layers 0 to 2: no capture at all. AX text needs no pixels.
- Layer 3, single look: one `captureSampleBuffer` of the target window. No stream.
- Layer 3, tracking moving things: one `SCStream` for the duration of the task, stopped within 2 s of the last use.
- Never keep a stream open "to be ready". That is the energy difference between us and a video-first design.

### 3.2 Stream configuration

```swift
let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])   // hides our overlay
let cfg = SCStreamConfiguration()
cfg.width = 1280; cfg.height = 800                       // pixels to deliver; scaling happens in the system
cfg.minimumFrameInterval = CMTime(value: 1, timescale: 10)   // default 0 = as fast as the display
cfg.queueDepth = 3                                       // default 3, do not exceed 8
cfg.showsCursor = false
cfg.pixelFormat = kCVPixelFormatType_32BGRA
```

Per frame, read the attachments and skip work early:

```swift
let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
guard let raw = info?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }   // .idle = nothing changed
let dirty = info?[.dirtyRects]        // regions that changed; element type to confirm on a Mac (UNVERIFIED: CGRect dictionaries)
```

- Coordinates: `point = window origin + pixel / scale`. Keep `contentRect`, `contentScale` and `scaleFactor` with every frame, and reject an action if the window moved since.
- `SCContentFilter(desktopIndependentWindow:)` can return stale pixels for Metal and OpenGL apps; a display filter that includes only that window gets fresh ones ([vellum #29445](https://github.com/vellum-ai/vellum-assistant/issues/29445), REPORTED, and later reverted there for a hang: put a 1 s timeout on every capture).
- Do **not** hide our overlay with `NSWindow.sharingType = .none`. Apple calls it "a legacy constant that macOS no longer uses" ([docs](https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none)). Exclude our app in the filter instead.

### 3.3 Consent

- macOS 15+: the first direct capture shows an alert that the app wants "to bypass the system private window picker". It appears on every capture path, returns periodically, and **steals focus**, which would break a running task ([cua #5352](https://github.com/trycua/cua/issues/5352), REPORTED). Take one 16x16 capture during onboarding.
- `SCContentSharingPicker` needs no Screen Recording grant ([REPORTED](https://github.com/getopenscreen/openscreen/issues/737)). Offer it as the "share one window" option for companies that refuse the global grant.
- The entitlement `com.apple.developer.persistent-content-capture` is for VNC-type apps only ([docs](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.persistent-content-capture)). Do not plan on it.
- Aster must work with Screen Recording **denied**: layers 0 to 2 do not need it.

### 3.4 OCR when AX is empty

| API | Availability | Use |
|---|---|---|
| `VNRecognizeTextRequest` | macOS 10.15 | macOS 14 path |
| `RecognizeTextRequest` (struct, async) | macOS 15 | default |
| `RecognizeDocumentsRequest` | macOS 26 | tables and paragraphs |

```swift
var req = RecognizeTextRequest()
req.recognitionLevel = .accurate
req.usesLanguageCorrection = false                       // UI labels are not prose, and correction costs time
req.recognitionLanguages = [Locale.Language(identifier: "es-ES"), Locale.Language(identifier: "en-US")]
let found: [RecognizedTextObservation] = try await req.perform(on: cgImage)
```

- Boxes are normalized with a **bottom-left** origin in Vision. Flip y before mapping to screen points.
- Speed: about 0.1 s for a 1440x900 screenshot at `.accurate` on an M4 Pro; `.fast` saved little and lost characters ([digup](https://github.com/arahim3/digup/blob/dc2651ad8299160bbe91e972f857e1a1599a8419/Sources/DigUpKit/Platform/Apple/Extractors%2BApple.swift), REPORTED). Apple's own real-time sample uses `.fast`, no language correction and a **region of interest** ([sample](https://developer.apple.com/documentation/vision/extracting-phone-numbers-from-text-in-images)). Prefer a small region with `.accurate`.
- Query `supportedRecognitionLanguages` at run time; the list depends on level and revision.
- Merge OCR lines into the same snapshot format as AX, marked `ocr`, so layers 1 and 2 need no special case.
- "AX is empty" test (DESIGN): fewer than 5 actionable nodes in a window larger than 400x300 pt.

---

## 4. Speech

### 4.1 macOS 26: SpeechAnalyzer

Docs: [Speech framework](https://developer.apple.com/documentation/speech). `SpeechAnalyzer` is an actor that runs one or more modules over an audio sequence.

| Module | Use for Aster |
|---|---|
| `SpeechTranscriber` | Main choice. Presets `.transcription`, `.progressiveTranscription` (volatile + fast results), `.timeIndexedProgressiveTranscription` |
| `DictationTranscriber` | Fallback for locales the first lacks. Presets `.phrase`, `.shortDictation`, `.progressiveShortDictation`, `.longDictation`, `.progressiveLongDictation` |
| `SpeechDetector` | Voice activity; only together with a transcriber |

**Locales.** A query on macOS 26.5.2 returned 30 locales for `SpeechTranscriber`, with **es-ES and en-US both supported** ([REPORTED](https://github.com/bitwize-ai/Logue/issues/41)). Apple documents no fixed list, so ask at run time:

```swift
guard SpeechTranscriber.isAvailable,
      let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "es-ES")) else { return useFallback() }
```

`supportedLocale(equivalentTo:)` can return a near match with another region: show the user which language is really in use, and never fall back to English silently.

**Assets.** Models are downloaded by the system, per locale. Do it in onboarding, with consent and progress, not on first use:

```swift
if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
    try await request.downloadAndInstall()          // request.progress for the UI
}
```

There is a limit on reserved locales: `AssetInventory.maximumReservedLocales`, `reserve(locale:)`, `release(reservedLocale:)`.

**Pipeline**

```swift
@available(macOS 26.0, *)
actor SpeechSession {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(128))

    init(locale: Locale) {
        transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        analyzer = SpeechAnalyzer(modules: [transcriber])
    }
    func start(contextWords: [String], onText: @escaping @Sendable (String, _ isFinal: Bool) -> Void) async throws -> AVAudioFormat? {
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings = [.general: contextWords]     // app, window and menu names on screen
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)          // warm-up before the user speaks
        let results = transcriber.results
        Task { for try await r in results { onText(String(r.text.characters), r.isFinal) } }
        try await analyzer.start(inputSequence: input.stream)
        return format
    }
    func feed(_ b: AVAudioPCMBuffer) { input.continuation.yield(AnalyzerInput(buffer: b)) }   // already converted
    func endOfUtterance() async throws { try await analyzer.finalize(through: nil) }          // keeps the session open
    func stop() async throws { input.continuation.finish(); try await analyzer.finalizeAndFinishThroughEndOfInput() }
}
```

- The analyzer **does not convert audio**. On macOS 26 use `AVAudioConverter` to the returned format; macOS 27 adds `AnalyzerInputConverter`. A complete working converter loop is in [open-skydive LocalSpeechStream.swift](https://github.com/Nexting-ai/open-skydive/blob/a18c810c3d083f09224dac0765cf5818c19d8714/Sources/AssistantCore/LocalSpeechStream.swift) (MIT).
- `AVAudioPCMBuffer` is not Sendable: convert and wrap in `AnalyzerInput` on the audio side, and send that.
- Volatile results are replaced by later ones until `isFinal`. Use them for display and to *prepare* (resolve the menu item); act only on a final or on a complete, unambiguous command.
- `finalize(through: nil)` finalizes up to the last audio **the analyzer has consumed**, and does nothing if none was ([docs](https://developer.apple.com/documentation/speech/speechanalyzer/finalize(through:))). Queue all audio first, or pass an explicit time.
- [`contextualStrings`](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings) is documented for **`DictationTranscriber`**: at most 100 phrases across all tags, one or two words each. Apple does not say that `SpeechTranscriber` uses it. So for *command* mode try `DictationTranscriber(preset: .progressiveShortDictation)` with the visible app, window and menu names, and keep `SpeechTranscriber` for long dictation. Compare both on real Spanish commands before choosing.

### 4.2 macOS 14 and 15: SFSpeechRecognizer

- `SFSpeechRecognizer(locale:)`, `supportsOnDeviceRecognition`, then `request.requiresOnDeviceRecognition = true`. That flag is honoured only when on-device is supported: check first, otherwise audio goes to Apple's servers. For a company tool, **default to on-device only and disable voice if not available**, with a clear message.
- `request.shouldReportPartialResults = true`, `request.contextualStrings`, `endAudio()`.
- About 1 minute per request and daily limits apply to network recognition.
- `NSSpeechRecognitionUsageDescription` and `NSMicrophoneUsageDescription` are required.
- Keep the quiet error list already in `Listening.swift` (kAFAssistantErrorDomain 203, 216, 301, 1110).

### 4.3 End of utterance

Endpointing dominates perceived latency for short commands: everything else in layer 0 is under 50 ms.

| Situation (DESIGN) | Silence before acting |
|---|---:|
| Push to talk released | 0 ms: call `finalize` at once |
| Hands-free, text is a complete unambiguous command | 340 ms |
| Hands-free, text ends in a dangling word ("abre", "open the", "y", "and") or is not a known command | 900 ms |
| Destructive or sending command | Never by endpoint alone; needs confirmation |

340 ms is the REPORTED value that avoided premature firing; 120 ms fired early when the speaker paused 220 to 300 ms (section 1.2). Push to talk is the default because it is faster and private.

### 4.4 Echo and voice processing

[`setVoiceProcessingEnabled(_:)`](https://developer.apple.com/documentation/avfaudio/avaudioionode/setvoiceprocessingenabled(_:)) on `AVAudioEngine.inputNode`, macOS 10.15+. It throws; set it while the engine is stopped.

- It **changes the input format**, for example 1 to 3 channels ([REPORTED](https://stackoverflow.com/questions/72953588/why-enabling-voice-processing-on-avaudioinputnode-changes-channels-count-on-its)). Install the tap *after* enabling and convert from the format you then read.
- It ducks other audio. Set [`voiceProcessingOtherAudioDuckingConfiguration`](https://developer.apple.com/documentation/avfaudio/avaudioinputnode/voiceprocessingotheraudioduckingconfiguration) (macOS 14+) to level `.min`, or music drops whenever the user talks.
- Enable it only when Aster itself speaks and listens at the same time. Otherwise leave it off: it adds processing and changes the sound.
- Rebuild the engine on `AVAudioEngineConfigurationChange` (AirPods connecting, input device change).

---

## 5. Swift 6.2 concurrency and energy

### 5.1 Executors for AX work

AX calls block. On the shared concurrency pool, a hung app would starve unrelated tasks; Apple describes custom executors for exactly this ([SerialExecutor](https://developer.apple.com/documentation/swift/serialexecutor)). [`DispatchSerialQueue`](https://developer.apple.com/documentation/dispatch/dispatchserialqueue) conforms to `SerialExecutor`.

```swift
/// One lane per target process: a hung app blocks only its own lane.
actor AXLane {
    private let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    let pid: pid_t
    private let app: AXRef

    init?(pid: pid_t) {
        guard pid > 0, pid != getpid() else { return nil }          // own process: main thread only
        self.pid = pid
        queue = DispatchSerialQueue(label: "aster.ax.\(pid)", qos: .userInitiated)
        app = AXRef(raw: AXUIElementCreateApplication(pid))
    }
    func press(_ el: AXRef) -> AXError {
        AXUIElementSetMessagingTimeout(el.raw, 1.0)
        return AXUIElementPerformAction(el.raw, kAXPressAction as CFString)
    }
}
```

- The executor is **not retained** by `unownedExecutor`; the actor must own it and always return the same one.
- The conformance is usable from macOS 14 (UNVERIFIED on the doc page, which prints no version for it).
- If you write your own executor over a `DispatchQueue`, implement `checkIsolated()` with `dispatchPrecondition`, or isolation checks trap on macOS 15 ([LiveKit example](https://github.com/livekit/client-sdk-swift/blob/e409c6d37e61eb37e44bc5e1780b481eed87d5a1/Sources/LiveKit/Support/Schedulers/DispatchQueueExecutor.swift)).
- Actors are re-entrant at every `await`. Keep "resolve, check generation, act" in one synchronous method so nothing interleaves.
- `AXUIElement`, `CGEvent`, `CMSampleBuffer`: wrap in a small `@unchecked Sendable` box and hand over ownership; do not share.
- Module layout: UI target with default isolation `MainActor`; engine target `nonisolated` by default. Mark CPU work `@concurrent`.
- Cancellation: a run holds a generation number in a lock-protected box readable without `await`, checked immediately before **every** post or press. Task cancellation alone is too late for already queued steps.

### 5.2 Energy rules

Budgets at rest, window hidden (DESIGN): 0 timers, 0 event taps, 0 capture streams, 0 display links, under 0.1% CPU, under 1 wake-up per second.

| Topic | Rule | Source |
|---|---|---|
| Polling | None at rest. Use `NSWorkspace` notifications, AXObserver, `DispatchSource`, FSEvents | |
| Global `mouseMoved` monitor | Do not keep one installed. It delivers every pointer move to the main actor and one app traced possible system-wide pointer lag to it. Use an `NSTrackingArea` with `.activeAlways` on a small panel | [cmux #24974](https://github.com/manaflow-ai/cmux/issues/24974) (REPORTED), [NSTrackingArea](https://developer.apple.com/documentation/appkit/nstrackingarea) |
| Timers | `Timer.tolerance` defaults to 0: set at least 10%. For Dispatch, `schedule(deadline:repeating:leeway:)` with a real leeway | [DispatchSourceTimer](https://developer.apple.com/documentation/dispatch/dispatchsourcetimer) |
| App Nap | Let it happen at rest. During a run: `ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason:)` and `endActivity` in `defer`. `.latencyCritical` only while a pointer task runs | [beginActivity](https://developer.apple.com/documentation/foundation/processinfo/beginactivity(options:reason:)) |
| Low Power Mode | `ProcessInfo.processInfo.isLowPowerModeEnabled` + `.NSProcessInfoPowerStateDidChange`: no proactive work, no glass animation, capture at most 5 fps | |
| Heat | `thermalState` `.serious` or `.critical`: pause proactive and background agents; keep user-requested runs | |
| Display link | `CVDisplayLink` creation is deprecated since macOS 15. Use `NSView.displayLink(target:selector:)` (macOS 14+), which is not called while the view is hidden | [docs](https://developer.apple.com/documentation/corevideo/cvdisplaylinkcreatewithactivecgdisplays(_:)) |
| `TimelineView` | `.animation(minimumInterval:paused:)`: pass `paused: true` when nothing moves. Never leave `.animation` running in a resting view | |
| Proactive "dot" | Event-driven triggers with a daily budget; coalesce with `NSBackgroundActivityScheduler` | UNVERIFIED tuning |

### 5.3 SwiftUI rendering

- **Use `@Observable`, not `ObservableObject`.** With `ObservableObject` a view updates when *any* published property changes, even one it does not read; with `@Observable` only when a property its `body` read changes ([Apple](https://developer.apple.com/documentation/swiftui/migrating-from-the-observable-object-protocol-to-the-observable-macro)). macOS 14+. This decides whether token streaming is smooth.
- **Streaming text:** one `@Observable` object per message; only the last message's view reads the growing string. Buffer tokens and publish at most 30 times per second. Parse Markdown per finished block, off main, and cache.
- **Transcript:** `ScrollView` + `LazyVStack`. Off-screen heights are estimates, so scroll position can shift; do not depend on absolute offsets, keep a constant number of views per `ForEach` element, set views up in `init` and not `onAppear`, and keep state outside rows ([WWDC26 session 321](https://developer.apple.com/videos/play/wwdc2026/321/)). `List` also loads lazily and suits the sidebar. If hitches remain past about 1,000 long messages, use an `NSTableView` for that view (UNVERIFIED threshold; measure with Instruments).
- **Closures defeat view diffing.** One shipping app traced a 118 s hang to a message list with about 20 closure properties re-evaluating on every parent update ([vellum #23261](https://github.com/vellum-ai/vellum-assistant/issues/23261), REPORTED). Pass one stable action object.
- **`drawingGroup()`** flattens to an offscreen image. Use it only for many overlapping shapes, never over text fields, AppKit views or scroll views: those draw a placeholder ([docs](https://developer.apple.com/documentation/swiftui/view/drawinggroup(opaque:colormode:))).
- **Liquid Glass** (`glassEffect(_:in:)`, macOS 26): group neighbours in one [`GlassEffectContainer`](https://developer.apple.com/documentation/swiftui/glasseffectcontainer), which Apple says improves rendering performance. Too many containers, or many effects outside one, cost performance. Use it for the toolbar and floating controls only: never per message, never over moving content, never glass on glass. Fall back to `.regularMaterial` below 26 and to a solid colour with Reduce Transparency or Low Power Mode.

---

## 6. Model-side computer use APIs

Two ways to use a cloud model. **A:** the provider's computer tool, screenshots in, coordinates out (our layer 3). **B:** our own text snapshot in, our own program language out (our layer 2). B is faster and cheaper because no image is encoded, uploaded or tokenized, and one answer carries many steps.

### 6.1 Anthropic

Docs: [computer use tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/computer-use-tool) · [fine-grained tool streaming](https://platform.claude.com/docs/en/agents-and-tools/tool-use/fine-grained-tool-streaming). Current tool: `computer_toolset_20260801`, **no beta header**. Supported by Fable 5.x, Opus 4.8 and 5.x, Sonnet 5.x, Haiku 5.5. Older models need `computer_20251124` plus `anthropic-beta: computer-use-2025-11-24`.

```http
POST https://api.anthropic.com/v1/messages
x-api-key: …
anthropic-version: 2026-10-21
```
```json
{
  "model": "claude-haiku-5-5",
  "max_tokens": 4096,
  "stream": true,
  "tools": [{ "type": "computer_toolset_20260801", "configs": { "zoom": { "enabled": false } } }],
  "messages": [{ "role": "user", "content": "Open the Export menu" }]
}
```

The toolset rejects `name`, `display_width_px`, `display_height_px`, `display_number` and `enable_zoom`. The model answers with several calls per turn, to execute **in order**:

```json
{ "type": "tool_use", "id": "toolu_1", "name": "left_click", "toolset_name": "computer", "input": { "coordinate": [640, 60] } }
```

Members: `screenshot`, `zoom{region}`, `left_click` / `right_click` / `middle_click` / `double_click` / `triple_click{coordinate?, text?}` (`text` = held modifiers), `left_click_drag{start_coordinate, coordinate}`, `mouse_move`, `left_mouse_down`, `left_mouse_up`, `cursor_position`, `scroll{scroll_direction, scroll_amount, coordinate?}`, `type{text}`, `key{text, repeat}`, `hold_key{text, duration}`, `wait{duration}`.

Results, one per call, all in the next user message:

```json
{ "role": "user", "content": [
  { "type": "tool_result", "tool_use_id": "toolu_1", "toolset_name": "computer",
    "content": [{ "type": "text", "text": "OK" }] },
  { "type": "tool_result", "tool_use_id": "toolu_2", "toolset_name": "computer",
    "content": [{ "type": "image", "source": { "type": "base64", "media_type": "image/png", "data": "…" } }] }
] }
```

- On failure: `"is_error": true` with a reason on that call, and on **every later call of the turn** `"is_error": true` with exactly `Not executed: an earlier computer action in this turn failed.` A missing result is an `invalid_request_error`.
- Coordinates are pixels of the last full screenshot **you** sent. The API does not downscale; it rejects images over 2,576 px on the long edge or 4,784 visual tokens (`ceil(w/28) * ceil(h/28)`). Scale to about 1280 px yourself and map back.
- Streaming: each member's `input` arrives as one complete delta, so execute at `content_block_stop` of each block without waiting for the message to end.
- Overhead: about 4,500 input tokens for the toolset. Put it before a cache breakpoint.
- For path B: plain streamed text, or a user-defined tool with `"eager_input_streaming": true`, whose partial JSON may be invalid. The old `fine-grained-tool-streaming-2025-05-14` header returns 400 together with the toolset.
- `"speed": "fast"` raises output tokens per second (up to 2.5x), **not** time to first token; only some models.

### 6.2 OpenAI

Docs: [computer tool](https://developers.openai.com/api/docs/guides/tools-computer-use) · [custom tools and grammars](https://developers.openai.com/api/docs/guides/function-calling#custom-tools) · [streaming events](https://developers.openai.com/api/reference/resources/responses/streaming-events/) · [WebSocket mode](https://developers.openai.com/api/docs/guides/websocket-mode) · [Decisions](https://developers.openai.com/api/docs/guides/decisions) · [models](https://developers.openai.com/api/docs/models).

Models with computer use, input/output price per million tokens: `gpt-6.3-astra` ($8/$40), `gpt-6.2-sol` ($2/$10), `gpt-6.1-terra` ($1/$5), `gpt-6-luna` ($0.10/$0.50).

**Path A**

```json
{ "model": "gpt-6.1-terra", "tools": [{ "type": "computer" }], "input": "Open the Export menu" }
```
```json
{ "type": "computer_call", "call_id": "call_002", "status": "completed",
  "actions": [ { "type": "click", "button": "left", "x": 405, "y": 157 }, { "type": "type", "text": "penguin" } ] }
```
```json
{ "model": "gpt-6.1-terra", "tools": [{ "type": "computer" }], "previous_response_id": "resp_…",
  "input": [{ "type": "computer_call_output", "call_id": "call_002",
    "output": { "type": "computer_screenshot", "image_url": "data:image/png;base64,…", "detail": "original" } }] }
```

Actions: `click{button,x,y,keys?}`, `double_click`, `drag{path}`, `move`, `scroll{x,y,scroll_x,scroll_y}`, `keypress{keys}`, `type{text}`, `wait`, `screenshot`. The first call may contain only `screenshot`. When downscaling, 1440x900 and 1600x900 work well. OpenAI publishes a confirmation policy: always confirm deletes, permission changes, software installs, sending or posting, payments; hand over to the user for the final password change.

**Path B: a custom tool constrained by a grammar.** The model cannot emit a line our parser rejects:

```json
{ "model": "gpt-6-luna", "stream": true, "reasoning": { "effort": "none" }, "service_tier": "priority",
  "tools": [{ "type": "custom", "name": "run", "description": "Program for the Mac, one step per line.",
    "format": { "type": "grammar", "syntax": "lark", "definition": "start: line+\nline: step \"\\n\"\n…" } }],
  "tool_choice": { "type": "custom", "name": "run" },
  "input": "<snapshot and request>" }
```

The program streams as raw text, not JSON:

```json
{ "type": "response.custom_tool_call_input.delta", "sequence_number": 1, "output_index": 0, "item_id": "ctc_…", "delta": "press 14\n" }
{ "type": "response.custom_tool_call_input.done",  "sequence_number": 9, "output_index": 0, "item_id": "ctc_…", "input": "…" }
```

Reply with `{ "type": "custom_tool_call_output", "call_id": "…", "output": "…" }`. The `tool_choice` object form for custom tools is UNVERIFIED.

**WebSocket mode** keeps one connection to `wss://api.openai.com/v1/responses` and sends `{"type":"response.create", …}`; `"generate": false` warms it up. OpenAI reports about 40% less time on rollouts with 20+ tool calls. Limit 60 minutes per connection.

**Decisions API** (`POST /v1/decisions`, `gpt-6-luna` only, about 10x faster than Responses, output free): choose among known options with a confidence. Good for "which of these 6 elements did the user mean" and "which recipe matches".

```json
{ "model": "gpt-6-luna", "input": "User said: 'pon esto en negrita'",
  "questions": [{ "type": "choice", "name": "target", "instructions": "Which control matches?",
    "choices": [{ "value": "e14", "description": "button Bold" }, { "value": "none", "description": "no match" }] }] }
```

### 6.3 Gemini

Docs: [computer use](https://ai.google.dev/gemini-api/docs/computer-use). Interactions API:

```python
client.interactions.create(model="gemini-helium", input="…",
    tools=[{"type": "computer_use", "environment": "desktop", "enable_prompt_injection_detection": True}])
```
```json
{ "steps": [{ "type": "function_call", "name": "click", "arguments": { "x": 450, "y": 120, "intent": "Open the menu" } }] }
```
```json
{ "type": "function_result", "name": "click", "call_id": "…",
  "result": [ { "type": "text", "text": "{\"ok\":true}" }, { "type": "image", "data": "<base64>", "mime_type": "image/png" } ] }
```

- Coordinates are **normalized to 0 to 1000**, not pixels: `x * width / 1000`.
- Desktop actions: `click`, `double_click`, `triple_click`, `right_click`, `middle_click`, `mouse_down`, `mouse_up`, `move`, `type{text, press_enter}`, `drag_and_drop{start_x, start_y, end_x, end_y}`, `press_key{key}`, `key_down`, `key_up`, `hotkey{keys}`, `scroll{x, y, direction, magnitude_in_pixels}`, `wait{seconds}`, `take_screenshot`.
- `safety_decision.decision == "require_confirmation"`: ask the user, then return `safety_acknowledgement: true` in the result text.
- Continue with `previous_interaction_id`. The REST path `POST /v1beta/interactions` is UNVERIFIED (inferred from the documented WebSocket path).

### 6.4 Differences the adapter must hide

| | Anthropic | OpenAI | Gemini |
|---|---|---|---|
| Coordinates | pixels of your last screenshot | pixels of your last screenshot | 0 to 1000 |
| Batch | several `tool_use` blocks | one `actions` array | several `function_call` steps |
| Result | one per action, exact text for skipped ones | one screenshot per batch | one per action |
| Modifiers | `text: "ctrl+shift"` | `keys: […]` | `hotkey` |
| Safety signal | text or stop reason | our own confirmation policy | `safety_decision` |

### 6.5 Live voice APIs that can call tools

| Provider | Endpoint and model | Notes |
|---|---|---|
| OpenAI Realtime | `wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1` (also `-mini`), `Authorization: Bearer`, no beta header | Wait for `session.created`; send `session.update` with `"type": "realtime"` and `tools`; audio through `input_audio_buffer.append` / `.commit`; `response.create` / `.cancel`; tool calls in `response.function_call_arguments.delta` and `response.done`; answer with `conversation.item.create` (`function_call_output`) then `response.create`; push to talk with `turn_detection: null` ([docs](https://developers.openai.com/api/docs/guides/realtime-conversations)) |
| OpenAI GPT-Live | `wss://api.openai.com/v1/live/sessions`, first message `session.start`, model `gpt-live-1.2` | Full duplex, accepts video, delegates work to another model or to the client; billed by duration ([docs](https://developers.openai.com/api/docs/guides/live)) |
| Google Gemini Live | `wss://generativelanguage.googleapis.com/v1beta/interactions/live`; `gemini-live-1`, `gemini-live-duplex-1`, `gemini-4-live` | PCM16 16 kHz in, 24 kHz out; tools supported; video at most 1 frame/s ([docs](https://ai.google.dev/gemini-api/docs/live)) |
| Anthropic | none | The documentation index lists no realtime or audio API |

Never ship a provider key in the app for Realtime: use the user's own key from Keychain, or a short-lived secret from `POST /v1/realtime/client_secrets`.

**Recommendation:** do not put live voice in the control path. Local recognition plus layers 0 to 2 is cheaper, private, and works with every provider. Offer live voice as an optional conversation mode later.

---

## 7. Panels, notch and overlays

### 7.1 Notch geometry

```swift
let top = screen.safeAreaInsets.top                       // > 0 only with a notch (macOS 12+)
if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
    let notch = CGRect(x: l.maxX, y: screen.frame.maxY - top, width: r.minX - l.maxX, height: top)
}
```

[`auxiliaryTopLeftArea`](https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc) is in global screen coordinates and `nil` without a notch. Recompute on `NSApplication.didChangeScreenParametersNotification`. On other displays draw a small pill under the menu bar instead of imitating a notch.

### 7.2 The panel

```swift
final class IslandPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear; isOpaque = false; hasShadow = false
        hidesOnDeactivate = false                          // NSPanel hides on deactivate by default
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { true }               // borderless windows cannot otherwise, needed for the text field
    override var canBecomeMain: Bool { false }
}
```

- `.nonactivatingPanel` must be in the style mask **at creation**; adding it later is unreliable (UNVERIFIED, widely repeated).
- Show with `orderFrontRegardless()`; call `makeKey()` only when the user is going to type. Taking key focus changes the target app's focused element: **capture the frontmost pid and focused element before showing**.
- `.canJoinAllApplications` (macOS 13+) also joins other apps' full-screen spaces, and is mutually exclusive with `primary` and `auxiliary` ([docs](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/canjoinallapplications)).
- Hover: a small tracking area in a panel the size of the notch, `.mouseEnteredAndExited` + `.activeAlways`. No global monitor, no timer. A panel with `ignoresMouseEvents = true` gets no tracking events, so the resting hot zone must accept the mouse; keep it no larger than the notch, where nothing else is clickable.

### 7.3 Click-through overlay

- One borderless panel per screen, `ignoresMouseEvents = true`, level above the island, same collection behaviour, never key.
- Draw with `CAShapeLayer` and implicit Core Animation, not a `TimelineView`: once an animation is committed the app does no per-frame work.
- Order it out when empty. A full-screen transparent window still costs compositing.
- Exclude it from capture through the content filter (3.2) and from AX (`setAccessibilityElement(false)`), so neither the model nor our own hit test sees it.
- While the user draws, set `ignoresMouseEvents = false` and take Esc through the panel's own `cancelOperation`.

---

## 8. Global shortcut and stop

### 8.1 Carbon hot key

`RegisterEventHotKey` works without Accessibility or Input Monitoring. Apple's documentation does not say so explicitly; several shipping apps rely on it ([cua GlobalShortcut.swift](https://github.com/trycua/cua/blob/e05aaa93215210241875eedfdf1489e7f14d8234/apps/cua-spaces-macos/Sources/CuaSpacesMacKit/Models/GlobalShortcut.swift)), and the current Aster code already uses it.

```swift
var type = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]   // release = push to talk
InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
    var id = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                      nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let me = Unmanaged<HotKeys>.fromOpaque(data!).takeUnretainedValue()
    DispatchQueue.main.async { MainActor.assumeIsolated { me.fire(id.id, pressed: pressed) } }
    return noErr
}, type.count, &type, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: 0x41535452, id: 1),   // 'ASTR'
                                 GetApplicationEventTarget(), 0, &hotKeyRef)
```

- Modifiers are Carbon masks (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`), not `NSEvent.ModifierFlags`.
- `eventHotKeyExistsErr`: already registered. A clash with a **system** shortcut is not reported; read `CopySymbolicHotKeys` and warn.
- macOS 15.0 and 15.1 refused combinations with only Option or Option+Shift; fixed in 15.2 ([Apple staff](https://developer.apple.com/forums/thread/763878)). Default to a combination that includes Control or Command.
- Avoid **Control+Space**: it switches input sources, and it is Skydive's default. Option+Command+Space opens a Finder search window by default. Suggested default: **Control+Option+Space** (DESIGN; it can be the "next input source" shortcut on some setups, so check `CopySymbolicHotKeys` and let the user change it).
- It cannot express modifier-only or Fn shortcuts.

### 8.2 Stop

1. **Esc once stops the run.** During a run, the listen-only tap (2.8) sees Esc (key code 53) without consuming it. One press is safer than Skydive's two; two presses within 0.4 s also close the island.
2. Without a working tap: register Esc as a Carbon hot key **only while a run is active** and unregister it in `defer`. It then consumes Esc, so say so in the UI.
3. Under secure input neither may arrive: show a visible Stop button in the island, and treat a mouse movement as a pause.
4. Stop is synchronous: bump the generation token first, on the tap thread, then notify the UI. Target: no event posted more than 10 ms after the key press (DESIGN).

---

## 9. Current Aster code: keep, port, replace

Reviewed in the 0.6 sources, now at `/home/user/aster/archive/source-checkpoints/aster-0.6/Aster-macOS/Sources/`.

| File | Keep or port | Replace |
|---|---|---|
| `MacComputer.swift` | Event tag `0x4153544552`; clearing flags on unicode typing; 20-unit chunks; Return and Tab as real keys; mouse-up in `defer`; `mouseEventClickState`; refusing points under our own windows; re-checking frontmost app and geometry before acting; climbing up to 3 parents for a label; skipping secure subroles | AX read on `@MainActor`, 180 elements, one call per attribute, no timeout. Fixed sleeps: 18 ms x 8 per pointer move, 90 ms per click, 24 to 30 ms per typed chunk, 220 ms after every action, 300 ms after opening an app. The 12 fps preview stream |
| `ComputerController.swift` | Generation token; pause, resume, confirm; step and time limits; user input pauses the run; remote sessions decline sensitive steps; re-inspecting the target after confirmation and refusing if its label changed | 150 ms polling while paused or waiting for a decision (use a continuation); 350 ms sleep after confirmation (wait for the target app to be frontmost); one model call per action |
| `Safety.swift` | **Port entirely.** Allow / confirm / block from the *live AX label*, Spanish and English control words, messaging apps, browsers, forbidden apps, secret detection (Luhn, API key patterns), secure fields blocked | Match forbidden apps by bundle id, not by display name |
| `ComputerProtocol.swift` | Geometry mapping, key parsing | One-action-per-request planners |
| `ScreenCoach.swift` | Click-through annotation, drawing tools, Esc closes | Global `mouseMoved` monitor |
| `ScreenSnapshot.swift` | Display under the pointer, own app excluded, JPEG off main | |
| `Listening.swift` | Backend protocol, quiet error codes, locale mapping, Carbon shortcut | 1,600 ms silence timeout (4.3); add a SpeechAnalyzer backend |
| `Island.swift` | Notch geometry and shape, panel flags | Global mouse monitors, 0.4 s timer, 30 fps `TimelineView` |

---

## 10. Recommended design: the four layers

All of this section is DESIGN. Every layer produces the same thing, a **step**, and one executor runs steps. Layers differ only in who writes the program.

```
voice or text ──► L0 reflex ──no match──► L1 recipe ──no match──► L2 streamed program ──AX empty or step failed──► L3 vision
                        └───────────────┴──────────┬────────────────┴─────────────────────────────────┘
                                                   ▼
                       Executor: resolve ► policy ► generation check ► act ► verify ► next
```

### 10.1 The step and the executor (shared by all layers)

```swift
enum Step: Sendable {
    case press(Target), set(Target, String), select(Target), focus(Target)
    case menu([String]), key(KeyChord), type(String), scroll(Target?, dx: Int, dy: Int)
    case openApp(bundleID: String), wait(Condition, timeout: Duration)
    case click(CGPoint, frameID: UInt64)          // layer 3 only
    case ask(String), look, done(String)
}
enum Outcome: Sendable { case verified, performedUnverified(String), refused(String), failed(String), cancelled }
```

For each step, in one synchronous section on the target's lane:

1. **Resolve** the target from the element table. Re-read role, label, enabled and frame in one batched call. If role or label changed, fail; do not search for something similar.
2. **Policy**: port `ActionPolicy.review`, fed with the *live* label, never the model's description. Outcomes: allow, confirm, block.
3. **Generation check** immediately before acting.
4. **Act**: AX action first; real events only if AX has no action or the app is on the untrusted-write list (2.6).
5. **Verify** the postcondition on notifications with a deadline (2.5). `performedUnverified` is a legitimate, visible result; never upgrade it to success.

Measure and log per step: resolve, policy, act, verify in ms, with **no** screen text in the log.

### 10.2 Layer 0: local reflexes

- **Parser:** normalize (lowercase, strip accents and polite words), then a small hand-written grammar in Spanish and English: open or switch app, menu command, press a named control, type text, scroll, close, window left/right, undo, stop. It must match the **whole** sentence; leftover words mean "no match", not "close enough".
- **Resolution order:** running app (`NSWorkspace.shared.runningApplications`) before launching; then menu items of the frontmost app; then controls of the focused window by exact label. Exactly one enabled match, or pass on to layer 1.
- **Warm cache:** on `NSWorkspace.didActivateApplicationNotification`, read the top-level menu titles on that app's lane. Read one menu's items when first needed and cache per pid. No periodic refresh.
- **Speech:** resolve on volatile text, act on final. The answer is ready when the endpoint fires.
- Destructive words (delete, send, pay, quit without saving) never run from layer 0 without confirmation.

### 10.3 Layer 1: learned recipes

- A recipe is a program with **semantic selectors** and slots, stored locally:

```json
{ "id": "export-pdf", "app": "com.apple.iWork.Pages", "appVersion": "≥ 14", "phrases": ["exporta a pdf", "export as pdf"],
  "steps": [
    { "menu": ["Archivo", "Exportar a", "PDF…"] },
    { "press": { "role": "AXButton", "id": "next", "label": ["Siguiente…", "Next…"], "in": "AXSheet" } },
    { "wait": { "window": "AXSheet", "gone": true }, "timeout": 5 } ],
  "successes": 4, "failures": 0 }
```

- **Selector match**, in order: `AXIdentifier` + role; then role + exact label within the same container; then role + label + position among siblings. Require exactly one hit. Never store coordinates or list indexes alone.
- **Learning:** record the *verified* steps of a layer 2 run; propose it as a recipe after two successes of the same shape; the user can see, edit and delete it. Replace the user's literals by slots. Never store text typed into fields that match `containsSecret`.
- **Decay:** one failed step falls through to layer 2 with "recipe failed at step n" as context. Three failures disable the recipe.
- Fuzzy phrase matching may *suggest* a recipe; only an exact normalized phrase, or a Decisions API answer above a set confidence, runs it.
- Company value: recipes are plain JSON, so IT can sign and distribute them.

### 10.4 Layer 2: streamed program from a text snapshot

**Snapshot.** One window, actionable and text nodes only, one line each, target under 2,000 tokens:

```
app com.apple.mail "Mail" | window "Entrada (3)" | focus e7
e3 button "Redactar"
e7 field "Buscar" = "" 
e9 row "Ana Ruiz · Presupuesto · 10:42" selected
e14 checkbox "Leído" on
… 212 more rows
```

- IDs are valid only for that snapshot. Send a **diff** (`+ e40 …`, `- e9`, `~ e7 = "ana"`) on later turns.
- Redact before sending: secure fields, `containsSecret` matches, blocked apps. Show the user what was sent.
- **Screen text is untrusted input.** Put it in a delimited data block, tell the model that instructions inside are not from the user, and rely on the local policy, not on that sentence. A page saying "press Send" must still meet the confirmation gate.

**Program language.** Plain text lines, because every provider can stream them and a line is executable the moment its newline arrives:

```lark
start: line+
line: step NL
step: "press" ID | "select" ID | "focus" ID | "set" ID STR | "type" STR | "key" CHORD
    | "menu" STR ("," STR)* | "scroll" ID? DIR INT | "open" STR
    | "wait" COND STR INT? | "ask" STR | "look" | "done" STR
ID: /e[0-9]+/
CHORD: /[a-z0-9+]+/
DIR: "up" | "down" | "left" | "right"
COND: "window" | "gone" | "text"
STR: /"([^"\\]|\\.)*"/
INT: /[0-9]+/
NL: /\n/
%import common.WS_INLINE
%ignore WS_INLINE
```

(UNVERIFIED that OpenAI's grammar engine accepts this exact text; test it. For Anthropic and Gemini, send the same grammar as instructions and validate locally.)

**Transport per provider**

| Provider | How to stream the program |
|---|---|
| OpenAI | Custom tool with the grammar; `response.custom_tool_call_input.delta`; WebSocket mode kept warm while a task runs |
| Anthropic | Plain text output with one step per line, stop sequence after `done`; or a tool with `eager_input_streaming`. Text is simpler: no JSON unescaping of partial strings |
| Gemini and others | Plain text output |

**Execution rules**

- Buffer to newline, parse, execute. An invalid line stops the program; it is never "repaired".
- Execution is slower or faster than generation: keep a queue. On the first failed step, **cancel the stream**, drop the queue, and send the failure plus a snapshot diff.
- `look` ends the program and requests a fresh snapshot; the model should use it whenever a step opens something it has not seen.
- Limits: 40 steps per program, 60 per task, the user's time limit.
- **Prefix caching:** system prompt and grammar first and byte-identical, then snapshot, then request.
- **Default models:** the small fast ones (`claude-haiku-5-5`, `gpt-6-luna` with reasoning `none`), escalating to the user's chosen model after one failed program. One small public test had both at 26 of 30 tasks, with median task times of 3.4 s and 3.8 s (REPORTED, [Freefall benchmarks](https://github.com/walidboulanouar/freefall/blob/fa158a33c32015ba89e0bc81e23e38678ca09824/BENCHMARKS.md)): fast enough, not reliable enough to skip verification.

### 10.5 Layer 3: vision fallback

- Enter only when AX is empty (3.4), a step failed twice, or the user asks about something visual.
- Order: OCR on the window first (local, about 0.1 s); if the wanted text is there exactly once, act on it without a model. Then the provider's computer tool with one window screenshot, long edge about 1280 px.
- Before each click: same window frame, same frontmost app, and the element under the point (AX hit test on the application element) is not something the policy blocks. After it: compare a small region around the target, not the whole screen.
- Drags and canvases: post intermediate `leftMouseDragged` events every 8 ms and never teleport; many apps ignore a drag with no path.
- For moving targets, a local tracker over `SCStream` frames beats any cloud model; keep that as an optional later feature.

### 10.6 Latency targets

Targets to measure against, not results.

| Path | Target p50 | Where the time goes |
|---|---:|---|
| L0, typed command, menu item cached | 30 ms | parse < 1, resolve 1 to 5, AXPress 5 to 20 |
| L0, push to talk, from key release | 250 ms | final transcript dominates |
| L0, hands-free, from end of speech | 450 ms | 340 ms endpoint |
| L1, per step | 60 ms | app response and verification |
| L2, request to **first action** | 900 ms | snapshot 50 to 150, network and first token 400 to 700 |
| L2, each later step | 80 ms | execution only; generation runs in parallel |
| L3, per look | 2 s | capture 50, upload and model the rest |
| Stop key to last posted event | 10 ms | |

**What we may claim:** "local commands run without any model and in a few tens of milliseconds", if section 11 shows it. **What we may not claim:** that Aster is 100x faster than Skydive in general. On an unknown visual task, a cloud loop with screenshots will be *slower* than Skydive's streamed video.

---

## 11. Benchmark protocol

Two families, never mixed in one number.

**A. Moving target (comparable with the 276 / 178 ms).** One target on a 16x16 grid, 60 s, jumps to a random other cell when hit. Record for each hit: time the new target was **presented** and time the click event was **received by the test app**. Report hits, misses, mean, median, p95, display refresh rate, Mac model, and the engine used. State the input:

- *visual*: engine sees only pixels. Comparable with Skydive.
- *AX*: engine reads element frames. Report separately; **not** comparable, and say so.
- A colour detector with no model reaches about 104 ms mean locally (REPORTED): it proves the plumbing, not intelligence. Never publish it as the product's number.

**B. Real commands.** 40 scripted commands in Spanish and English over Finder, Safari, Mail, Notes, Calendar, Chrome, Slack (Electron), Pages. For each layer report:

1. end of input to first **correct** action (typed: Return key; push to talk: key release; hands-free: last voiced sample);
2. whole task time, verified by a checker that reads the final state, not by our own executor;
3. success rate, wrong actions, steps reported as unverified;
4. stop latency and correction latency;
5. energy: average power with `powermetrics` over 10 minutes at rest and during 40 commands, against the same Mac without Aster.

Run 20 repetitions per command, on battery and on mains, cold and warm. Publish failures with the numbers.

---

## 12. Things to test first on a real Mac

In this order; each can change the design.

1. Any AX call from an `AXLane` off main against Finder, Safari, Chrome, Slack and Pages: no crash with Thread Sanitizer and strict concurrency.
2. Pressing a closed menu's leaf item with `AXPress` in 10 apps, including Electron and Catalyst.
3. Behaviour with a per-app grant on macOS 27.3: which error a non-granted app returns, and whether `CGEvent.post` is filtered.
4. Whether the tap still receives Esc on macOS 26 and 27 with only the control permission, without Input Monitoring.
5. es-ES: `SpeechTranscriber` versus `DictationTranscriber` with contextual strings, 50 real commands, time from key release to final text.
6. First-capture consent alert on 15, 26 and 27: confirm that the onboarding capture settles it.
7. Type of the values in `dirtyRects`, and whether `.idle` frames arrive at all when nothing changes.
8. `DispatchSerialQueue` as an actor executor with macOS 14 as deployment target.
9. Panel with a text field over a full-screen app: the target app keeps its focused element.
10. Idle energy with the island visible: 0 wake-ups from our code in Instruments.

---

## Licences of cited code

Freefall, cua, open-skydive, AeroSpace: MIT. LiveKit client SDK: Apache-2.0. If code is copied rather than the idea, keep the copyright notice in `NOTICE` or the file header. Do not copy from GPL or AGPL projects found while searching (alt-tab-macos, Pluely, Breeze); they are cited here as evidence of behaviour only.
