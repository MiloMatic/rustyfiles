# Marketplace packages (macOS, proof of concept)

A package adds things to rustyfiles without being code that runs inside it. It is a
`package.json` that says what it adds, plus programs of its own. rustyfiles draws every menu
and control itself and only runs those programs. This is the same idea as the add-ons
(HyperDownload): a separate program, never a plug-in.

No package comes with rustyfiles: the app has the Marketplace, and every package is one the user
adds. For now they come from a local folder; later a community index could be another source.
**Settings › Marketplace** lists them and installs, updates, turns on or off and uninstalls them.
Nothing runs until you install one.

Community packages, and the guide for making one, are kept apart from rustyfiles in the
[rustyfiles-packages](https://github.com/MiloMatic/rustyfiles-packages) repository, which Settings › Marketplace links to (its **GitHub**
button).

## Where things are

```
~/Library/Application Support/rustyfiles/marketplace/
  source/                         packages on offer: one subfolder (with package.json) or .zip each
  installed/<id>/<version>/       an installed package's files
  installed/<id>/state.json       {"version": "0.1.0", "enabled": true}
```

`RF_MARKETPLACE_DIR` points rustyfiles at another marketplace folder, for testing.

Installing unpacks the package next to the version in use. Then it checks the package and
switches `state.json`, and only after that are the old versions removed, so a failed update
leaves the old version working. An update keeps the package on or off as it was. When an install
is refused is in the [packages guide](https://github.com/MiloMatic/rustyfiles-packages#installing-updating-and-removing).

In code, sources follow the `PackageSource` protocol (`macos/Sources/RustyFiles/Marketplace.swift`):
`list()` returns what a source offers, and `fetch(_:into:)` puts one package's files in a folder.
`LocalPackageSource`, the local folder, is the only kind so far. A remote index would be another
source, and nothing else would need to change.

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

- A remote index (only `LocalPackageSource` exists).
- Signatures or checksums for local packages. Anything put in the source folder is trusted as much
  as the user who put it there.
- Settings of a package's own.
- Packages for the Windows app.
