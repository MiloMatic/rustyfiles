# Making a Marketplace package (macOS)

This guide is for people who want to write a package for rustyfiles' Marketplace. How the
Marketplace itself works in rustyfiles is in [README.md](README.md).

A package adds things to rustyfiles without putting any code inside it. It is a folder with a
`package.json`, which says what the package adds, and the package's own programs. rustyfiles
draws every menu item, button and card itself, and runs your program when the user asks for it.
Your program talks back through its arguments, its output and its exit code. It never runs inside
rustyfiles.

No package comes with rustyfiles. Every package is one that the user adds.

## What a package can and cannot do

| A package can | A package cannot |
| --- | --- |
| Add actions to the files' right-click menu (**Quick Actions** submenu) | Add items anywhere else in menus, toolbars or the sidebar |
| Add a card to the details pane, with a report, one dropdown of choices, one checkbox and one button | Draw its own controls or windows inside rustyfiles, or add more than one button to a card |
| Add a dropdown to the command bar that filters the list **by extension** (and folders) | Filter by size, date, contents or name, or sort the list |
| Run any program you ship: a Swift tool, a shell script, a Python script, … | Run code inside rustyfiles, or read its settings or state |
| Read and write files, use the network and the Mac's frameworks (it runs as the user) | Run on its own: a program only runs when the user uses what it adds |
| Show progress and an error on a Status Center card | Show notifications or alerts of its own through rustyfiles |
| Have the new files it made selected afterwards | Choose the selection, change folder or open tabs |
| Use the icons rustyfiles has (see [Icons](#icons)) | Bring its own icon images |
| Say what each version changed (`changes`) | Have settings of its own (not done yet) |

Packages are for the macOS app only. The Windows app has no Marketplace.

**Trust.** rustyfiles does not sandbox packages or check signatures. A package's programs can do
anything the user can do, so a package is trusted as much as whoever made it. Write programs that
only touch the files they are given, and never overwrite those files unless the user asked for it
(see the `toggle` checkbox in [detailSections](#detailsections-a-card-in-the-details-pane)).

## Quick start: a package in five minutes

This package adds a **Sort lines** card for a text file. The card shows how many lines the file
has, and its button saves a sorted copy beside the file. It is a shell script, so nothing needs
to be built.

1. Make the folder in the place where rustyfiles looks for packages:

   ```
   ~/Library/Application Support/rustyfiles/marketplace/source/sort-lines/
     package.json
     bin/sort-lines
   ```

2. `package.json`:

   ```json
   {
     "id": "sort-lines",
     "name": "Sort lines",
     "version": "0.1.0",
     "description": "A Sort lines section in the details pane for one text file: how many lines it has, and a button that saves a sorted copy beside it.",
     "author": "you",
     "contributes": {
       "detailSections": [
         {
           "id": "sort",
           "title": "Sort lines",
           "icon": "list",
           "fileTypes": ["public.plain-text"],
           "button": "Sort",
           "program": "bin/sort-lines",
           "args": ["sort", "{paths}"],
           "report": { "program": "bin/sort-lines", "args": ["report", "{paths}"] }
         }
       ]
     }
   }
   ```

3. `bin/sort-lines`, made executable with `chmod +x bin/sort-lines`:

   ```sh
   #!/bin/sh
   # sort-lines report <file>   prints the card's lines
   # sort-lines sort <file>     saves "Name (sorted).txt" beside the file
   set -e
   file="$2"
   case "$1" in
   report)
       n=$(wc -l < "$file" | tr -d ' ')
       echo "{\"type\":\"status\",\"tone\":\"ok\",\"text\":\"$n lines\"}"
       echo '{"type":"text","text":"Sort saves a sorted copy beside the file."}'
       ;;
   sort)
       out="${file%.*} (sorted).txt"
       if [ -e "$out" ]; then echo "$(basename "$out") is there already." >&2; exit 1; fi
       sort "$file" > "$out"
       # (a name with " or \ in it would need escaping: a real package uses a JSON encoder)
       echo "{\"type\":\"created\",\"path\":\"$out\"}"
       ;;
   *)
       echo "usage: sort-lines report|sort <file>" >&2
       exit 2
       ;;
   esac
   ```

4. Try the program on its own first:

   ```
   bin/sort-lines report ~/Desktop/some.txt
   ```

5. In rustyfiles, open **Settings › Marketplace**, click **Look again**, then **Install** on
   Sort lines. Select a `.txt` file: the card is under the file's details.

## The package folder

```
my-package/
  package.json        what the package adds (required, at the top)
  bin/…               its programs: any file that can be run (a binary, or a script with #!)
  …                   anything else the programs need
```

To share a package, zip the folder. The zip may have `package.json` at its top, or a single
folder that has it. Put the folder or the `.zip` in
`~/Library/Application Support/rustyfiles/marketplace/source/`, then click **Look again**. When
that folder has more than one version of a package, the newest is offered.

Keep the programs' execute permission in the zip. rustyfiles unpacks it with `ditto`, which
keeps it, and `zip -r` and Finder's Compress also keep it.

Packages written in Swift can be built the way the packages in the `rustyfiles-packages`
repository are: its `build.sh` builds every folder that has a `package.json` and a
`Package.swift`, copies the programs that the manifest names into `bin/`, and zips each package
as `<id>-<version>.zip` (`RF_UNIVERSAL=1` builds for Apple silicon and Intel). Those packages
are also complete examples of each kind of contribution.

## package.json

```json
{
  "id": "sort-lines",
  "name": "Sort lines",
  "version": "0.2.0",
  "description": "Shown under the name in Settings › Marketplace.",
  "author": "you",
  "minAppVersion": "0.1.0",
  "changes": [
    { "version": "0.2.0", "notes": ["What this version changed, one line per change."] },
    { "version": "0.1.0", "notes": ["The first version."] }
  ],
  "contributes": {
    "contextActions": [ … ],
    "detailSections": [ … ],
    "toolbarFilters": [ … ]
  }
}
```

| Field | Required | What it is |
| --- | --- | --- |
| `id` | yes | Lower case `a-z 0-9 . - _`, not starting with a dot. It must never change: it is how an update finds the installed package. |
| `name` | yes | Shown in Settings › Marketplace. |
| `version` | yes | Numbers with dots (`1.2.0`); a leading `v` is ignored. A higher version is offered as an update. Only `a-z 0-9 . - _`. |
| `description` | no | Shown under the name: say what the package adds and where it appears. |
| `author` | no | Shown beside the version. |
| `minAppVersion` | no | The oldest rustyfiles it works with; the install is refused on an older one. |
| `changes` | no | What each version changed. When an update is offered, **What's new** lists the notes of every version after the installed one. |
| `contributes` | yes | What the package adds: any of the three lists below. |

Every `program` is a path inside the package, such as `bin/tool`. Every `id` inside
`contributes` should stay the same across versions, because what the user chose in a card is
remembered by package and section id.

## The program's side

This is the same for every program rustyfiles runs (actions, a card's button, a card's report):

- It is started directly, **not through a shell**: each item of `args` is one argument, with
  no quoting, globbing or `$VARIABLES`. Write a script with a `#!` line if you need a shell.
- Placeholders in `args`:
  - `{paths}` becomes the selected files' full paths, one argument each;
  - `{folder}` becomes the folder shown;
  - `{choice}` becomes the id of the option chosen in a card's dropdown;
  - `{toggle}` becomes a card's checkbox `value` when it is ticked, and is left out when it is not.

  Without `args`, the program gets the paths only.
- It runs in the folder shown (its working directory), with `RF_PACKAGE_DIR` set to the package's
  own folder, and the rest of the environment as rustyfiles has it. Its stdin is empty.
- It runs off rustyfiles' main thread, so a slow program never freezes the window. There is no
  time limit.
- It may print JSON lines on stdout, one object per line. Lines that are not JSON are ignored.
- It ends with exit code 0 when all went well. Otherwise it ends with another code and the reason
  on stderr: the Status Center card shows the last three lines of stderr.
- Stopping its Status Center card sends it `SIGTERM`. Remove any half-written file when that
  happens, and write to a temporary name first so a stopped run leaves nothing broken.
- Texts that you print are shown as you write them: rustyfiles does not translate them.

The lines that an action or a card's button may print:

```
{"type":"progress","done":3,"total":10}            moves the Status Center card's progress
{"type":"created","path":"/…/photo (small).jpg"}   a file it made (or changed): selected when the folder is listed again
```

After the program ends, whether it succeeded or not, the folder is listed again.

## contextActions: right-click actions

```json
{ "id": "remove-bg", "title": "Remove Background", "icon": "image-minus",
  "fileTypes": ["public.image"], "multiple": true,
  "program": "bin/quick-actions", "args": ["remove-bg", "{paths}"] }
```

| Field | What it is |
| --- | --- |
| `id`, `title`, `icon` | The menu item. |
| `fileTypes` | UTType identifiers. The action is offered when **every** selected item conforms to one of them. Leave it out for all items. |
| `multiple` | Whether it is offered when more than one item is selected. Default: false. |
| `submenu` | Actions of a package with the same `submenu` title are shown together in a submenu with that name (Convert Image ▸ PNG, JPEG, HEIC). |
| `program`, `args` | What runs (see [The program's side](#the-programs-side)). |

The actions are in the files' **Quick Actions** submenu, the last item of the right-click menu.
They are not offered inside archives or in the Trash.

## detailSections: a card in the details pane

```json
{ "id": "encode", "title": "Encode video", "icon": "video",
  "fileTypes": ["public.movie"], "multiple": true, "button": "Encode",
  "program": "bin/video-encoder", "args": ["encode", "{choice}", "{toggle}", "{paths}"],
  "choices": [
    { "title": "Instagram", "options": [
      { "id": "instagram-reel", "title": "Instagram Reel / Story",
        "detail": "1080 × 1920 (9:16) · the middle is kept · H.264, AAC" } ] },
    { "title": "Formats", "options": [ … ] } ],
  "toggle": { "title": "Replace file", "value": "--replace" },
  "report": { "program": "bin/video-encoder", "args": ["report", "{paths}"] } }
```

When the selected items match `fileTypes` and `multiple`, the details pane shows a card under the
item's details. It has the icon and `title`, "For the N selected items" when there is more than
one, and then:

- **`choices`** (optional): one dropdown. Each group's `title` is a heading in it, and the chosen
  option's `detail` is shown under it. `{choice}` becomes the option's `id`. The choice is
  remembered per package and section, so the next files get the same one.
- **`toggle`** (optional): one checkbox, left of the button. It is off at first, and is then
  remembered per package and section. Use it for something the user must ask for, like
  overwriting the file.
- **`button`**: the button's title ("Run" if left out). It runs `program` the way an action
  runs, with the same Status Center card. A program that changes a selected file itself should
  print `created` with that file's path: the card then checks the file again.
- **`report`** (optional): a program that is run as soon as the card is shown, to say something
  about the files before anything is done. The card shows "Checking…" and its button is off
  until the report ends. It is stopped when the selection changes.

What a report prints becomes the card's contents:

```
{"type":"status","text":"3 issues found","tone":"warning"}   beside the title (under it when too long)
{"type":"heading","text":"Errors"}                            a small heading
{"type":"row","label":"Open edges","value":"3","tone":"warning","detail":"…"}   label left, value right; detail is the tooltip
{"type":"row","label":"Self-intersecting faces","value":"3","help":"…"}   help: a ? after the label that shows the text at once
{"type":"text","text":"…"}                                    a paragraph; a thin line separates it from rows above it
{"type":"button","enabled":false}                             the button off: nothing to do
```

`tone` is `ok` (green), `warning` (orange) or `error` (red); without one the text is plain. When
a report fails, the last lines of its stderr are the status, in red, and the button stays on. A
report is kept for the file's path, size and date and the package's version, so selecting the
file again shows it at once. Make reports fast, and never change files in one.

## toolbarFilters: a dropdown in the command bar

```json
{ "id": "types", "title": "Types", "icon": "funnel", "program": "bin/extension-filter" }
```

The dropdown sits before the Filter button, one per pane. Its program is started the first time
the dropdown is used and **keeps running**. It runs in the package's folder (not the folder
shown), and it talks with rustyfiles in JSON lines on its stdin and stdout:

```
rustyfiles → program   {"type":"folder","entries":[{"name":"a.jpg","ext":"jpg","uti":"public.jpeg","isDir":false}, …]}
program → rustyfiles   {"type":"options","options":[{"id":"ext:html","label":"HTML","count":1},
                         {"id":"group:image","label":"Images","count":4,"children":[{"id":"kind:image","label":"All","count":4}, …]}, …]}
rustyfiles → program   {"type":"select","ids":["ext:jpg","folders"]}
program → rustyfiles   {"type":"predicate","extensions":["jpg","/"]}
```

- `folder` comes when the program starts and whenever the pane shows a folder or lists it again.
  `entries` holds every item the list could show. `ext` is the lower-case extension, and `""` for
  no extension and for folders.
- `options` may be sent at any time. `count` is optional. An option with `children` is a submenu:
  its own id is never ticked.
- `select` carries the ids the user ticked (`[]` when the choice is cleared). After a `folder`,
  the current choice is sent again if there is one.
- `predicate` says which items to keep, and it is **declarative**: rustyfiles filters by it
  without asking about each file. `extensions` holds the extensions to keep, `""` for files with
  no extension and `"/"` for folders. An empty list means no filter.
- The program must end when its stdin closes. What it writes to stderr goes to rustyfiles' own
  stderr. If it crashes, it is started again the next time the dropdown is used.

The choice belongs to the tab and starts over in each folder.

## Icons

An `icon` is a [Lucide](https://lucide.dev) name, such as `list`, `image-minus` or `video`.
rustyfiles has only the icons listed in
[`macos/icons.txt`](../macos/icons.txt), and draws any other name as a puzzle piece. Pick one from
that list.

## Installing, updating and removing

When the user clicks **Install** or **Update**, rustyfiles unpacks the package beside the version
in use and checks it. Only then does it switch to the new version and remove the old one, so a
failed update leaves the old version working. The install is refused when:

- `id` or `version` holds characters other than `a-z 0-9 . - _`, or starts with a dot;
- `minAppVersion` is newer than rustyfiles;
- a `program` is missing, cannot be run, or points outside the package (an absolute path, `..`,
  or a link that leads out);
- the files are not the id and version that were listed.

An update keeps the package on or off as it was. Turning a package off hides what it adds and
ends its filter programs. Uninstalling removes its files. Files that its programs made are kept.

To release a new version, raise `version`, add its notes at the top of `changes`, and put the new
folder or zip in the source folder. The user then sees **Update to x**, **What's new**, and
Settings › Marketplace (1).

## Trying a package

- Run each program on its own in Terminal first, with the arguments that rustyfiles would give
  it, and check its JSON lines and exit code.
- To keep your own rustyfiles settings out of it, start rustyfiles with
  `RF_MARKETPLACE_DIR=<an empty folder>`. It then uses `<folder>/source` and `<folder>/installed`
  instead of the ones in Application Support.
- After changing an installed package, raise its `version` (or uninstall it and install it again):
  rustyfiles runs the installed copy, not the one in the source folder.

## Before you share a package

- `id` is final, and `version` is raised for every release, with a line in `changes`.
- `description` says what the package adds and where it appears.
- Programs never overwrite the files they are given unless the user ticked a checkbox for it.
- A stopped run (`SIGTERM`) leaves no half-written files.
- Errors are a short sentence on stderr, with an exit code other than 0.
- File names with spaces, quotes and non-English letters work: `"…"` and `\` in JSON are escaped.
- The icons are in `macos/icons.txt`.
- The zip keeps the programs' execute permission.
