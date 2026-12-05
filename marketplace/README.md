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
- **The folder for your own packages** on the Mac (`source/`, below), for a package being made or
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
  source/                         the folder for your own packages: one subfolder (with package.json) or .zip each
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
`RemotePackageSource` reads the GitHub index and downloads a zip; `LocalPackageSource` reads the
folder for your own packages. Each listing keeps the source it came from, which installs it.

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
  is signed, and a package in the folder for your own packages is not checked at all. Anything put in the source folder is trusted as much
  as the user who put it there.
- Settings of a package's own.
- Packages for the Windows app.
