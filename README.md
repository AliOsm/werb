<div align="center">

# werb

**Ship your web app as a native desktop and mobile app.**

A cross-platform webview runtime in pure Ruby. Half a megabyte, no Electron, no Rust.

Werb takes any web app (Rails, Sinatra, Hanami, Django, Laravel, Phoenix,
Next.js, whatever serves your pages) and makes it a native app for macOS,
Windows, Linux, iOS and Android. Its runtime is Ruby source compiled ahead
of time by [Spinel](https://github.com/matz/spinel), and it renders with the
web view each operating system already has.

[Getting started](docs/getting-started.md) · [Configuration](docs/configuration.md) · [Commands](docs/commands.md) · [Packaging](docs/packaging.md) · [Bundled apps](docs/bundling.md) · [Signing](docs/signing.md) · [Mobile](docs/mobile.md) · [Benchmarks](docs/benchmarks.md) · [How it works](docs/how-it-works.md) · [Contributing](docs/contributing.md)

</div>

---

## Install

```bash
gem install werb
```

Or add it to your app's Gemfile:

```bash
bundle add werb
```

Then get this computer ready to build, once:

```bash
werb configure
```

## All of it

This is everything you write to make your web app a native app:

```ruby
# werb.rb
Werb.configure do |app|
  app.name = "My App"
  app.url  = "https://myapp.com"
end
```

And everything you run:

```bash
werb dev                 # see it in a desktop window
werb dist                # get the installer to hand out
werb dist ios android    # and the phone apps (experimental)
```

There is nothing else to learn. No new language, no API to call from your
pages, no project to restructure. Your app keeps its routes, views, CSS and
JavaScript exactly as they are; werb puts a native window around it and
packages the result. Everything further down this page is optional.

## Documentation

| | |
|---|---|
| **[Getting started](docs/getting-started.md)** | Install, a new app, an app you already have, what your users need |
| **[Configuration](docs/configuration.md)** | Everything `werb.rb` can say: window, icon, splash, any language |
| **[Commands](docs/commands.md)** | `new`, `init`, `dev`, `preview`, `configure`, `build`, `dist` |
| **[Packaging](docs/packaging.md)** | `.dmg`, Windows Setup, `.deb`, `.rpm`, `.tar.gz`, `.ipa`, `.apk` |
| **[Bundled apps](docs/bundling.md) · [Signing](docs/signing.md)** | werb finds your Apple identity; notarization; Android keys |
| **[Mobile](docs/mobile.md)** | iOS and Android: settings, icons, launch screens, what was checked |
| **[Benchmarks](docs/benchmarks.md)** | Desktop and mobile, against Electron, Tauri, Flutter, React Native and native |
| **[How it works](docs/how-it-works.md)** | The runtime, the system web views, the platforms |
| **[Contributing](docs/contributing.md)** | The vision, what fits it, and how to work on werb |

## Highlights

- **Pure Ruby, top to bottom.** The command-line tool, the packagers and the
  native runtime are all Ruby. There is no C, Rust, Go or JavaScript layer to
  install, read or maintain, and a test in this repository keeps it that way.
- **Half a megabyte.** The runtime is a single native program of about 0.5 MB.
  No browser engine is bundled.
- **No toolchain.** The compiled runtimes ship inside the gem. Building an app
  is packaging, so it needs nothing but Ruby.
- **Every system from one machine.** A Mac can produce the Windows installer
  and the Linux packages, and the other way round.
- **Ready to hand out.** `.dmg` for macOS, a Setup program for Windows,
  `.deb` / `.rpm` / `.tar.gz` for Linux.
- **Your app stays as it is.** Same views, CSS, JavaScript and Turbo.
- **Phones too.** The same `werb.rb` builds an iOS and an Android app, with
  icons and launch screens made for you. Experimental: see [Mobile](docs/mobile.md).

## Benchmarks

The same web page, <https://alkimist.dev/>, put in an app by each tool and
measured the same way on an Apple M2.

### Desktop: werb against the rest

| Compared with | werb is smaller | werb builds faster | werb starts faster | werb uses less memory |
|---|---:|---:|---:|---:|
| Electron | **564×** | **14×** | **1.53×** | **1.48×** |
| Ruflet | **177×** | **450×** ¹ | **1.46×** | **1.41×** |
| Flutter | **83×** | **265×** | **1.42×** | **1.11×** |
| Tauri 2 | **6.9×** | **556×** | **1.12×** | **1.03×** |
| Rust (wry + tao) | **1.6×** | **132×** | **1.30×** | **1.04×** |

### Mobile: app size and speed

| | Android app | Compared with werb | iOS app | Compared with werb | Launch to page loaded (Android) |
|---|---:|---:|---:|---:|---:|
| **werb** | **0.32 MB** | baseline | **0.30 MB** | baseline | **2025 ms** |
| Rust (Tauri 2) | 5.82 MB | 18× larger | 7.17 MB | 24× larger | 2370 ms |
| Flutter | 15.18 MB | 48× larger | 15.05 MB | 50× larger | 3171 ms |
| React Native | 18.86 MB | 59× larger | 18.83 MB | 62× larger | 2377 ms |
| Ruflet | 46.26 MB | 145× larger | 40.82 MB | 135× larger | not measured |
| Native (Kotlin, Swift) | 0.01 MB | 25× smaller | 0.09 MB | 3.3× smaller | 1890 ms |

On phones werb is level with native Kotlin and Swift on speed and memory,
and native is smaller. These were measured in the iOS Simulator and an
Android emulator, not on real phones, and the times come from werb's
previous, larger runtimes.

Every number, how it was measured and every caveat:
**[Benchmarks](docs/benchmarks.md)**.

## Platforms

| System | Runtime | Web view | Checked on every push |
|---|---:|---|---|
| macOS, Apple Silicon and Intel | 0.47 MB | WebKit (built in) | yes |
| Windows 10 / 11, x64 | 0.47 MB + 0.2 MB loader | WebView2 | yes |
| Linux, x86_64 and arm64 | 0.54 MB | WebKitGTK 4.1 | yes, Ubuntu 22.04 |
| iOS 15 and later (experimental) | 0.25 MB | WKWebView | yes, in the Simulator |
| Android 7 and later (experimental) | 0.28 MB | System WebView | yes, in an emulator |

## Status

Werb is young. What is not done yet:

- **Phones are experimental.** iOS and Android apps build, sign and run in
  the Simulator and an emulator on every push, but werb has not yet been
  run on a real phone or sent through the App Store or Google Play.
- **Signing.** Windows shows a SmartScreen warning for the unsigned
  installer. Apple signing is done (see Signing), but notarization and an
  install on a real iPhone have not been tried yet.
- The Windows `.exe` file has no icon of its own yet (its window, shortcuts
  and *Installed apps* entry do).
- No Windows ARM runtime, AppImage or Flatpak.
- Linux is verified under a virtual display rather than on a physical desktop.
- Passkeys and other native integrations are not exposed to the page yet.

## Vision

werb does one thing: it bundles one web app into one native app.

- **One app, one window.** werb is not a browser. No tabs, no address bar,
  no bookmarks. Your app brings its own navigation.
- **Small and fast first.** Half a megabyte and a quick start are the
  point. A feature that costs size, memory or start-up time has to earn it.
- **Ruby all the way down.** The runtime, the packaging and the installers
  are Ruby, compiled with Spinel. No C, Rust, Swift, Kotlin or JavaScript
  in the project.
- **The same everywhere.** What works on one system should work on the
  others. A feature for only one system is the exception.
- **Nothing to learn.** One `werb.rb`, a handful of commands, and your web
  app unchanged.
- **Any web app.** Rails, Sinatra, Django, Laravel, Node: if it answers on
  a URL, werb ships it.

Contributions are very welcome, as long as they fit this vision. See
[Contributing](docs/contributing.md).

## License

MIT
