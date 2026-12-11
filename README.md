# FileTidy

**English** | [한국어](README.ko.md)

**Website:** [itchworks.net/en/filetidy](https://itchworks.net/en/filetidy)

A macOS app that organizes files and photos into folders by type, resolution, size, date or person. It can also find similar photos and small photos and move them to the Trash. The app is in English and Korean.

![The organize screen](docs/organize-en.png)

## Why I made it

I had tens of thousands of photos and videos piled up across many folders, and I'd been sorting them by type and size with scripts. Instead of editing a script every time, I wanted an app where I pick the folders and the rules, run it, and see the result.

## Features

### Organize Files
- Choose photos, videos, documents, music, or archives and installers, or type in your own file extensions.
- Split files into folders by type, resolution, size, date and person, in any order.
- **People** groups photos that show the same face into folders named `Person 001`, `Person 002` and so on. You can rename them in the preview. Photos without a clear face are skipped.
- See the number and size of files per folder before anything happens.
- Skip files you've already organized and handle only new ones.
- Organize only one copy of identical files. The others stay where they are.
- Save settings you use often, and export the result as CSV.

### Similar Photos
Groups copies of the same photo that differ only in size or quality. The largest one is kept, and you choose which ones go to the Trash. To clean up every group at once, click **Keep Largest, Trash the Rest**.

![The similar photos screen](docs/similar-en.png)

### Small Photos
Finds photos no larger than 320×240, 640×480, HD, Full HD or a size you enter, and moves them to the Trash.

### Open and preview
In any menu, double-click a photo in the results to open it. Tap it with three fingers, or point at it and press Space, to preview it with Quick Look.

## Language

The app follows your Mac's language: Korean on a Korean Mac, English everywhere else. To pick one yourself, open **FileTidy → Settings…** (⌘,) and choose English or 한국어. Folder names the app creates, such as `Photos` or `사진`, follow the same setting.

## Safety

- The default is **copy**, which keeps your originals.
- Existing files with the same name are never overwritten.
- Photos aren't deleted right away. They go to the Trash after you confirm.
- At least one photo is kept in every group of similar photos.
- When you **move** files to another drive, the original is deleted only after the copy is confirmed to be identical.
- You can undo the last operation. Once you empty the Trash, photos in it can't be restored.

Back up important files, and try a small folder first.

## Install

You need an Apple Silicon Mac with macOS 14 or later. So far it has only been tested on macOS 27.

1. Download the DMG file from [Releases](https://github.com/taeStyle/FileTidy/releases/latest), open it, and drag `FileTidy.app` to the Applications folder. From then on the app tells you when a new version is out and can update itself.
2. Open the app. It isn't signed with an Apple certificate, so macOS may block it. If it does, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. If macOS asks whether to allow access to a folder, allow it.

## Good to know

- Files without a capture date use their modification date.
- The resolution of some videos, such as MKV and WebM, may not be readable. Those go into an "Unknown resolution" folder.
- Files that are only in iCloud and not downloaded to your Mac are skipped.
- The app doesn't send your files anywhere. It uses the internet only to check for new versions, and sends nothing but the app name and version.
- Sorting by person only compares how similar faces are. It doesn't find out who they are. To use the same folder next time, the app saves each person's face features on your Mac in `~/Library/Application Support/FileTidy/people-*.json`. Delete those files to make it forget.
- Sorting by person relies on a macOS feature that Apple doesn't document, so a macOS update could break it.

## Build it yourself

You need the Xcode command line tools.

```bash
./build.sh   # creates build/FileTidy.app
./test.sh    # tests the core features on practice files
```

## License

[MIT](LICENSE)

---

Built with [Claude Code](https://claude.com/claude-code).
