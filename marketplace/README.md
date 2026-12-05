# Marketplace packages (macOS, proof of concept)

A package adds things to rustyfiles without being code that runs inside it. It is a
`package.json` that says what it adds, plus programs of its own. rustyfiles draws every menu
and control itself and only runs those programs. This is the same idea as the add-ons
(HyperDownload): a separate program, never a plug-in.

No package comes with rustyfiles: the app has the Marketplace, and every package is one the user
adds. **Settings › Marketplace** lists the **Installed** packages (on or off, with Update, Turn
on/off and Uninstall) and the **Available** ones (with Install). Nothing runs until you install
one. Available packages come from two sources:

- **GitHub**: the community's packages, listed by `index.json` in the rustyfiles-packages
  repository. Each entry is a package's `package.json`, the URL of its zip (a GitHub release) and
  the zip's SHA-256, as `addons.json` is for add-ons. The page reads only the list; a zip is
  downloaded when the user clicks Install or Update, and one whose SHA-256 is not the listed one
  is not installed.
- **Local packages**, a folder on the Mac (`source/`, below), for a package being made or
  one passed on by hand. Packages from GitHub are never put there: they are installed straight
  into `installed/`.

When both offer a package, the newer version is listed. The page reads the sources each time it
is shown and when that folder changes. If GitHub cannot be reached, a card says so and the
user's own packages are still listed. Uninstalling removes a package from the Mac; it is then listed
as available again.

Community packages, and the guide for making one, are kept apart from rustyfiles in the
[rustyfiles-packages](https://github.com/MiloMatic/rustyfiles-packages) repository, which Settings › Marketplace links to (its **GitHub**
button).

## Where things are

```
~/Library/Application Support/rustyfiles/marketplace/
  source/                         Local packages (the Marketplace's Local packages button opens it): one subfolder (with package.json) or .zip each
  installed/<id>/<version>/       an installed package's files
  installed/<id>/state.json       {"version": "0.1.0", "enabled": true}
```

For testing, `RF_MARKETPLACE_DIR` points rustyfiles at another marketplace folder, and
`RF_MARKETPLACE_INDEX` at another index (a URL or a file; `none` leaves GitHub out).

Installing unpacks the package next to the version in use. Then it checks the package and
switches `state.json`, and only after that are the old versions removed, so a failed update
leaves the old version working. An update keeps the package on or off as it was. When an install
is refused is in the [packages guide](https://github.com/MiloMatic/rustyfiles-packages#installing-updating-and-removing).

In code, sources follow the `PackageSource` protocol (`macos/Sources/RustyFiles/Marketplace.swift`):
`list()` returns what a source offers, and `fetch(_:into:)` puts one package's files in a folder.
`RemotePackageSource` reads the GitHub index and downloads a zip; `LocalPackageSource` reads
Local packages. Each listing keeps the source it came from, which installs it.

## Making a package

How to write a package, what it can and cannot do, `package.json` and the protocols its programs
speak are in the [rustyfiles-packages](https://github.com/MiloMatic/rustyfiles-packages#making-a-package) README. Its `hello-world` package,
two shell scripts with one of each contribution, is the place to start.

## Where packages show up in rustyfiles

- **contextActions**: the files' **Quick Actions** submenu, the last item of the right-click menu
  (above the Services macOS adds), as in Finder. It holds, in Finder's order: rustyfiles' own
  Rotate Left (Rotate Right with ⌥), Markup, the packages' actions, and **Customise…**, which
  opens Settings › Marketplace. Actions are not offered inside archives or the Trash. (Markup
  is a system extension, `com.apple.MarkupUI.Markup`, that any app may open, so rustyfiles opens
  Apple's own.)
- **detailSections**: a card in the details pane, under the selected item's details.
- **toolbarFilters**: a dropdown before the Filter button in the command bar, one per pane.
- **panels**: a panel at the bottom of the sidebar (`place: "sidebar"`, above Settings, folded
  with its title) or a card in the details pane (`place: "details"`, after the sections). Its
  program describes its controls and rustyfiles draws them (below).
- **webPanels**: the same places, with an HTML page of the package. Only for packages installed
  from Local packages (below).

## Panels: controls a package describes, drawn by rustyfiles

A detail section has one dropdown, one checkbox and one button, because rustyfiles draws a fixed
card. A panel has whatever controls its package wants, without rustyfiles changing: the package's
program sends a tree of controls (rows, columns, text, sliders, steppers, fields, checkboxes,
dropdowns, segmented controls, buttons, progress, pictures, lists, key/value rows) as JSON lines,
and rustyfiles draws it with AppKit, the same controls as the rest of the window. The program
gets the window's folder and selection and the user's use of the controls, and answers with new
trees or small updates. The protocol and every control are in the
[packages guide](https://github.com/MiloMatic/rustyfiles-packages#panels-controls-of-your-own-in-the-sidebar-or-the-details-pane).

Why not web views: a web page in a panel costs a WebKit process of some 40 MB and more per panel,
and it looks and behaves unlike the rest of the app. Measured with the example below, rustyfiles
went from about 127 MB to 192 MB with one web panel shown. A native panel costs only its
program: the Hello panel's shell script waits at 0 % CPU and 2 MB.

rustyfiles holds every panel to limits, so no package can make the window slow however it is
written (`PackagePanelLimits` in `PackagePanelSession.swift`):

- A panel's program starts when the panel is shown, and is ended 30 seconds after it is hidden
  (folded, or another file selected), unless a task of it is running. Turning the package off,
  removing it or quitting ends it at once.
- Lines are read and written off the main thread. Trees that come quickly are drawn once a frame;
  controls with the same `id` are kept, so a slider being dragged is never interrupted.
- The selection is sent at most every 0.1 s, with at most 1000 paths. A `live` slider sends at
  most 20 events a second.
- At most 300 controls and 256 KB a line: over that, the panel is stopped and says why.
- Pictures are thumbnailed off the main thread at 512 pixels at most.
- A program that crashes takes only its panel down, which shows why and **Start again**.

In code: `PackagePanelSession.swift` (the program and the limits), `PackageView.swift` (drawing a
tree), `PackagePanels.swift` (the cards, and `PackagePanelHost`, which keeps a place's panels),
`PackageWebPanel.swift` (web panels). `Sidebar.swift` and `PackageSections.swift` host them.

## Web panels: for the user's own packages

A package may show an HTML page instead (`webPanels`) for a tool someone keeps for themselves.
`Marketplace.install` refuses a package with web panels from any source but Local packages,
checked on the downloaded files, and the Marketplace lists such a package from GitHub without an
Install button. The rustyfiles-packages repository does not take them (its `check.sh` refuses
them). The page is shown in a `WKWebView` that can read only the package's folder, cannot
navigate anywhere else and keeps no website data; it is made when the panel is shown and
released 30 seconds after it is hidden. It gets `window.rustyfiles` with `onContext`, `run`
(a program of the package, through `PackageActions.run`) and `setHeight`.

## A filter's choice in a tab

**The choice belongs to the tab and starts over in each folder.** Going to another folder in a
tab clears that tab's choice. Other tabs keep theirs, including tabs that show the same folder.
To keep the choice across folders instead, set `PackageFilterRules.keepAcrossFolders` to `true`
in `macos/Sources/RustyFiles/PackageFilters.swift`.

While a choice is active, the button is drawn as on and its title shows how many options are
ticked, for example "Types (2)" for a dropdown titled Types. The menu has a check mark by each
ticked option and a **Clear** item. It is a normal menu, so it closes after each click: to tick
several options, open it again.

## Not done yet

- Signatures: a GitHub package's zip is checked against the SHA-256 in the index, but neither
  is signed, and a package in Local packages is not checked at all. Anything put in the source folder is trusted as much
  as the user who put it there.
- Settings of a package's own.
- Panels are not read by VoiceOver beyond what AppKit's controls give, and a sidebar panel is not
  told when it is scrolled out of sight (only when folded or hidden).
- Packages for the Windows app.
