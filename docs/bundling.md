# Bundled apps (offline)

A hosted app is a window on your server. A bundled app *is* the app: one
package holding your web app, its server, the interpreter that runs it, its
dependencies and its database. It installs like any other app and runs with
no network and nothing else installed. One line asks for it:

```ruby
app.bundle true
```

werb works out what runs the app from the app itself: the first word of
`app.server` is traced to its interpreter (through a script's first line, a
virtual environment, a version manager's shim), and where there is no
command, from the project's own files. It then asks that interpreter where it
lives, copies it, and lets the project's own tool bring in the dependencies.
Ruby, Python, PHP and Node are known; [any other](#any-other-language) can be
described in `werb.rb` in the same words.

**Sinatra, or any Rack app**

```ruby
# werb.rb
Werb.configure do |app|
  app.name = "Notes"
  app.bundle true
  app.server = "bundle exec rackup -o 127.0.0.1 -p %{port}"
  app.setup  = "bundle exec ruby setup.rb"   # optional: create or migrate the database
end
```

```ruby
# wherever the app opens its database
DB = SQLite3::Database.new(File.join(ENV.fetch("WERB_DATA", __dir__), "notes.sqlite3"))
```

**Rails**

```ruby
# config/werb.rb
Werb.configure do |app|
  app.name = "Notes"
  app.bundle true
end
```

```yaml
# config/database.yml: the production database goes in the user's data folder
production:
  primary:
    <<: *default
    database: <%= File.join(ENV.fetch("WERB_DATA", "storage"), "production.sqlite3") %>
```

```ruby
# config/environments/production.rb: the app is served on the user's own computer, over http
config.assume_ssl = ENV["WERB_DATA"].nil?
config.force_ssl  = ENV["WERB_DATA"].nil?
```

Give the other production databases of a Rails 8 app (`cache`, `queue`,
`cable`) the same `WERB_DATA` line, and `config/storage.yml` too if you use
Active Storage on disk. `werb build` refuses to go on while `database.yml` or
`force_ssl` are still set for a server, and says what to write. Rails starts
with `bin/rails server -b 127.0.0.1 -p %{port}` and is set up with
`bin/rails db:prepare`. Assets are precompiled into the package.

**Hanami**

```ruby
# config/werb.rb
Werb.configure do |app|
  app.name = "Notes"
  app.bundle true
end
```

Nothing in the app needs editing. A Hanami app reads its database's place
from `DATABASE_URL`, so werb sets that to a SQLite file in the user's data
folder and `HANAMI_ENV` to `production`. It starts with
`bundle exec puma -C config/puma.rb -b tcp://127.0.0.1:%{port}`, is set up
with `bundle exec hanami db migrate --no-dump`, and leaves the `cli` gem
group (Hanami's generators) out with `development` and `test`.

**Django**

```ruby
# werb.rb
Werb.configure do |app|
  app.name = "Notes"
  app.bundle true
end
```

```python
# mysite/settings.py
SECRET_KEY = os.environ.get("WERB_SECRET", "only-for-development")
DEBUG = "WERB_DATA" not in os.environ
ALLOWED_HOSTS = ["127.0.0.1", "localhost"]
DATABASES = {"default": {"ENGINE": "django.db.backends.sqlite3",
                         "NAME": Path(os.environ.get("WERB_DATA", BASE_DIR)) / "db.sqlite3"}}
```

The Python is the one the project uses: `.venv/bin/python` if the project has
a virtual environment, else `python3`; either way the real installation
behind it is what gets copied. Dependencies come from `requirements.txt`
(`pip install --target`, into the package). With gunicorn among them the app
starts with `python -m gunicorn <project>.wsgi --bind 127.0.0.1:%{port} --threads 4`,
without it with Django's own `runserver --noreload`; it is set up with
`python manage.py migrate --noinput`. `werb build` refuses to go on while
`settings.py` does not mention `WERB_DATA`.

**Laravel**

```ruby
# werb.rb
Werb.configure do |app|
  app.name = "Notes"
  app.bundle true
end
```

Nothing in the app needs editing: Laravel takes its settings from the
environment, and werb sets them. The database is SQLite in the user's data
folder (`DB_DATABASE`), `APP_KEY` is each user's own, and everything Laravel
writes (`storage`, its caches, compiled views) goes to the data folder
(`LARAVEL_STORAGE_PATH` and the `APP_*_CACHE` variables). Dependencies come
from `composer install --no-dev`. It runs on PHP's own server with Laravel's
routing, in one process, and is set up with `php artisan migrate --force`.
The `.env` file stays out of the package.

**Node**

```ruby
# werb.rb
Werb.configure do |app|
  app.name = "Notes"
  app.bundle true
  app.setup = "node migrate.js"   # optional
end
```

```js
// the server listens where it is told, and keeps its data where it is told
server.listen(Number(process.env.PORT), process.env.HOST);
const db = new DatabaseSync(path.join(process.env.WERB_DATA || __dirname, "notes.db"));
```

With no `app.server` the app starts with `node .` (what `package.json` names
as `main`), with `HOST=127.0.0.1`, `PORT` and `NODE_ENV=production` set.
Dependencies come from `npm ci --omit=dev` when there is a
`package-lock.json`.

Then, as always:

```bash
werb dist
```

```text
Packaged Notes 1.0.0 for macos-arm64, with the app and what runs it inside
  build/macos-arm64/Notes.app            (37.8 MB)
  dist/Notes-1.0.0-macos-arm64.dmg       (13.9 MB)
```

`app.server` and `app.setup` replace the commands above (`app.setup = false`
for none). A command you write must name `%{port}` and `127.0.0.1`, so that
nothing else on the network can reach the server.

## Any other language

Everything werb knows about a language is a description: a table of plain
values in [`lib/werb/runtimes.rb`](../lib/werb/runtimes.rb). The code that
bundles and the program that starts the server name no language at all (a
test keeps it so). The same words work in `werb.rb`, so an app in a language
werb has never heard of is bundled by describing it:

```ruby
python = `python3 -c "import sys; print(sys.base_prefix)"`.strip

Werb.configure do |app|
  app.name = "Notes"
  app.bundle runtime: python,                                # the interpreter's folder on this computer
             exclude: ["lib/python*/test", "**/__pycache__"],  # what of it to leave behind
             path: ["runtime/bin"],                          # where its programs are, inside the package
             env: { "PYTHONHOME" => "%{runtime}", "NOTES_DB" => "%{data}/notes.db" },
             unset: ["PYTHONPATH", "VIRTUAL_ENV"]
  app.server = "python3 server.py --host 127.0.0.1 --port %{port}"
  app.setup  = "python3 migrate.py"
end
```

When `runtime:` is given, nothing werb knows is added: that is the whole
description. Without it, what you give is laid over the description werb
found (more to `exclude`, another `env` entry, your own `install`).

| Word | Says |
|---|---|
| `runtime` | The interpreter's folder on this computer, carried into the package as `runtime/` |
| `include`, `exclude` | What of that folder is carried, and what is not (`*` within a name, `**` across folders) |
| `carry` | Other folders to carry: place in the package => folder on this computer |
| `copy`, `write` | A file under a second name; a file with the text you give |
| `path` | Folders of the package that hold programs. The first word of a command is looked for there |
| `install` | Commands run in the copy of the app to bring its dependencies in (`install_env`, `install_unset`: their environment) |
| `cache` | Folders of the app that `install` fills, kept between builds |
| `prune` | What is removed from the copy of the app afterwards |
| `env`, `unset` | The server's environment: what is set, and what a developer's terminal may have set and must go |
| `folders` | Folders made in the user's data folder |
| `program`, `probe`, `tools` | Where the interpreter is, questions put to it (`%{name}` is the answer), and other tools the install step uses |
| `checks`, `notes` | What the app's own files must say, and what to tell the developer |
| `rules`, `platforms` | Settings that apply when the project has certain files or lines, or on one system |

In any value, `%{root}` is the installed package, `%{app}` and `%{runtime}`
its two folders, `%{data}` the user's data folder (`%{data_url}` as an address
writes it), `%{port}` the port, `%{version}` the app's version, and
`%{secret}` and `%{key}` a secret of 128 and of 32 characters made for each
user on first start.

Whatever the language, the same work is done on what was carried: every
program and library is found (Mach-O on macOS, ELF on Linux), each library it
loads from outside the system is brought into the package and the reference
rewritten to be relative, scripts that name their interpreter by a folder of
your computer are pointed at the one in the package, everything is signed on
macOS, and the build fails if anything still refers to a place outside the
package and the system.

## What goes in

| In the package | Where it comes from |
|---|---|
| `app/` | Your app's folder, without what the ignore list names, and with its dependencies where its own tool puts them (`vendor/bundle`, `python_modules`, `vendor`, `node_modules`). Nothing is installed on your computer |
| `runtime/` | The interpreter the project uses, copied from your computer |
| `libs/` | Shared libraries the interpreter and the dependencies load (OpenSSL, ICU, libyaml and the like) |
| `werb-serve` | Half a megabyte: starts the server, stops it, and knows no language |
| The runtime | The same half megabyte as a hosted app |

Left out by default: `.git`, `.github`, `.bundle`, `log`, `tmp`, `test`,
`spec`, `coverage`, `node_modules`, `storage`, `vendor/bundle`, the build and
dist folders, SQLite files (`*.sqlite3`, `*.sqlite`), `.env` files,
`config/master.key` and `config/credentials/*.key`, and for each language its
own (virtual environments and `__pycache__`, Composer's `vendor`, which the
install step makes again). Add your own, written as in a `.gitignore`:

```ruby
app.bundle ignore: ["docs", "*.psd", "/design"]              # more to leave out
app.bundle without: ["development", "test", "staging"]       # Ruby: gem groups to leave out
```

Everything in the package can be read by whoever installs it. Do not ship a
secret that guards something on your servers.

## The user's data

The installed app is read-only, and is replaced whole by each new version. So
whatever the app writes belongs in the user's own data folder, which the
server is given as `WERB_DATA`:

| System | `WERB_DATA` |
|---|---|
| macOS | `~/Library/Application Support/<app.identifier>` |
| Linux | `$XDG_DATA_HOME/<app.identifier>`, normally `~/.local/share/<app.identifier>` |
| Windows | `%LOCALAPPDATA%\<app.identifier>` |

Installing a newer version leaves that folder alone, so the data stays.
`app.setup` is how the database catches up: it runs before the server on the
first start after installing, and again on the first start of each new
`app.version` (with `WERB_VERSION` set, and `WERB_PREVIOUS_VERSION` when there
was one). If it fails the app shows why and does not start, and it runs again
next time.

The same folder holds `server.log` (what the server printed since it last
started), `secret` (made once, private to the user) and `version`.

## How it runs

When the app is opened, the runtime picks a free port and starts
`werb-serve`, a second small program compiled from Ruby like the runtime
itself. It sets the environment, runs the setup command if the version is
new, and starts your server command with the interpreter inside the package.
The window shows the splash until the port answers, and then the app. When
the window closes, or the app is quit or killed outright, `werb-serve` stops
the server and everything the server started; a server never outlives its
window. If the server stops before it answers, the window shows the end of
its log and where the log is.

Every server is given:

| Variable | Value |
|---|---|
| `WERB_DATA` | The user's data folder |
| `PORT`, `WERB_PORT` | The port to listen on (also `%{port}` in `app.server`) |
| `WERB_SECRET` | 128 random characters, made on first start and kept in the data folder |
| `WERB_VERSION`, `WERB_ROOT` | `app.version`, and where the app is installed |

and each kind of app what it expects besides: `RAILS_ENV`, `RACK_ENV`,
`APP_ENV`, `HANAMI_ENV` and `NODE_ENV` as `production`, `SECRET_KEY_BASE`,
Laravel's `APP_KEY`, `DATABASE_URL` for Hanami, `DB_DATABASE` for Laravel,
`HOST=127.0.0.1` for Node, and the variables that keep each interpreter to
the package (`PYTHONHOME`, `PHPRC`, `GEM_HOME` and the like).

## Size

An interpreter and its library are tens of megabytes before any of your code,
so this mode is far from the half megabyte of a hosted app. Measured on an
Apple M2 with Homebrew's interpreters, the same notes page in each:

| App | Interpreter | Installed | `.dmg` | First page |
|---|---|---:|---:|---:|
| Sinatra 4.2 | Ruby 4.0 | 38 MB | 14.7 MB | 0.4 s |
| Hanami 3.0, as `hanami new` makes it (no assets) | Ruby 4.0 | 69 MB | 22.3 MB | 0.9 s |
| Rails 8.1, as `rails new` makes it | Ruby 4.0 | 97 MB | 32.2 MB | 1.3 s (3.3 s on the very first start) |
| Django 6.1 with gunicorn | Python 3.14 | 62 MB | 20.1 MB | 0.5 s (2.4 s on the very first start) |
| Laravel 13 | PHP 8.5 | 115 MB | 38.7 MB | 0.5 s |
| Node's own http and sqlite | Node 26 | 123 MB | 37.9 MB | 0.4 s |
| Python's own http.server and sqlite3, described in `werb.rb` | Python 3.14 | 39 MB | 13.8 MB | 0.4 s |

Homebrew's Node and PHP are built against many shared libraries (ICU alone is
33 MB), which all travel; an interpreter built as one program is smaller. On
Linux and Windows in CI, the Sinatra app with Ruby 3.4 is a 13 MB `.deb` and a
14 MB Setup, and the Node app a 39 MB `.deb`.

## Limits

- **Desktop only**: macOS, Windows and Linux.
- **Built on the system it is for.** The package carries the interpreter and
  the compiled dependencies of the computer that builds it, so a macOS app is
  built on a Mac, a Windows app on Windows, a Linux app on Linux, each for
  its own processor. Hosted apps still build for every system from one
  machine. To cover all three, build in CI: this repository's own workflow
  does (`bundled-build` in `.github/workflows/ci.yml`).
- **What has been tried.** Ruby on all three systems. Python, PHP and Node
  on macOS with Homebrew's builds, and Node on Linux as well. Python and PHP
  on Linux, and anything but Ruby on Windows, are described but have not
  been run: expect to adjust the description. An interpreter installed by a
  Linux distribution's own packages keeps its parts in shared places
  (`/usr`), which Ruby's description refuses.
- **The interpreter must be able to run from another folder.** Python, Node
  and PHP find their own library from where they are; Ruby needs to be told
  (`RUBYLIB`), which its description does. A PHP extension built as a
  separate file and switched on in your own `php.ini` is carried, but not
  switched on: say so in `write`.
- **SQLite** is the database this is made for: one file in `WERB_DATA`. A
  database that needs its own server is not bundled.
- **Libraries opened by name at run time are not seen.** werb follows what
  every program is linked to. A dependency that looks a library up only when
  it runs (ruby-vips looking for libvips, for example) will find it on your
  computer and not on your user's.
- **The app runs on systems as new as the one that built it.** On Linux the
  C library is the system's own; on macOS an interpreter was built for a
  macOS version and up (Homebrew's, for the one you are on). Build on the
  oldest release you support.
- **macOS needs Apple's command line tools** on the build machine (`otool`,
  `install_name_tool`, `codesign`).
- **Windows Setup unpacks with the `tar` that is part of Windows 10 and 11**,
  shows no progress while it does, and installs under a path of some length:
  a dependency with very long file paths can pass Windows' 260 character limit.
- **Signing is ad hoc**, as for hosted apps: every program inside is signed
  and the app verifies (`codesign --verify --deep --strict`), but handing it
  to others needs your Developer ID and notarization.
