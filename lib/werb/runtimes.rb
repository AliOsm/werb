module Werb
  # What werb knows about each language, as data. The engine that bundles an
  # app (desktop_bundle.rb) and the program that starts its server (shell/serve.rb)
  # know no language: they read a description like these. A developer can
  # write one in werb.rb with the same words (app.bundle runtime: …), for a
  # language that is not here.
  #
  # The words of a description:
  #
  #   match         files that show a project is of this kind (any one of them)
  #   interpreters  names its interpreter goes by ("python*"); the first word of app.server is traced to one
  #   program       where to look for the interpreter when app.server does not say: paths in the project, then names on PATH
  #   tools         other programs of the developer's computer that the install step uses, by name
  #   probe         questions put to the interpreter itself: its arguments, and the answer's name
  #   runtime       the interpreter's own folder, carried into the package as runtime/
  #   include       what of that folder is carried (all of it when not given)
  #   exclude       what of it is not
  #   carry         other folders to carry: place in the package => folder on this computer
  #   copy          files to have under a second name: copy => original, both in the package
  #   write         files to write: place in the package => text
  #   path          folders of the package that hold programs, searched first to last
  #   cache         folders of the app that the install step fills, kept between builds
  #   install       commands run in the copy of the app to bring its dependencies in
  #   install_env   their environment; install_unset: variables taken out of it first
  #   prune         what is removed from the copy of the app afterwards
  #   env           the server's environment; a list is joined as the system joins a PATH
  #   unset         variables a developer's terminal may have set, taken out
  #   folders       folders made in the user's data folder
  #   aliases       beginnings of a command, and what they are replaced by
  #   server, setup the default commands
  #   without       dependency groups left out (%{without})
  #   locate        names for parts of the project: the first * of the pattern is the answer
  #   checks        files of the app that must (or must not) say something, and what to tell the developer
  #   notes         things to tell the developer after building
  #   ignore        more of the app to leave out
  #   rules         settings that apply when the project has certain files or lines; later ones win
  #   platforms     settings for one system ("windows", "macos", "linux", or "unix" for the last two)
  #
  # In values, %{name} stands for an answer of `probe`, `tools` or `locate`,
  # %{program} for the interpreter found, %{stage} for the copy of the app
  # while it is built, %{runtime} and %{app} for those folders of the package,
  # and what serve.rb fills in when the app runs: %{root} %{data} %{data_url}
  # %{port} %{version} %{secret} %{key}.
  RUNTIMES = {
    "ruby" => {
      "name" => "Ruby",
      "match" => ["Gemfile.lock", "Gemfile"],
      "interpreters" => ["ruby"],
      "program" => ["ruby"],
      "probe" => { "prefix" => ["-e", "print RbConfig::CONFIG['prefix']"],
                   "ruby_version" => ["-e", "print RbConfig::CONFIG['ruby_version']"],
                   "arch" => ["-e", "print RbConfig::CONFIG['arch']"] },
      "runtime" => "%{prefix}",
      "include" => ["bin/ruby", "lib/ruby/%{ruby_version}", "lib/ruby/gems/%{ruby_version}/specifications/default",
                    "lib/ruby/gems/%{ruby_version}/gems/bundler-*"],
      "exclude" => ["**/*.a", "**/*.o"],
      # `bundle` as a file this Ruby can run.
      "write" => { "runtime/bin/bundle" => "#!/usr/bin/env ruby\nrequire \"rubygems\"\nload Gem.bin_path(\"bundler\", \"bundle\")\n" },
      "path" => ["app/vendor/bundle/ruby/%{ruby_version}/bin", "runtime/bin"],
      "cache" => ["vendor/bundle"],
      "without" => %w[development test],
      "install" => ["%{program} -S bundle install --jobs 4", "%{program} -S bundle clean --force"],
      "install_unset" => ["BUNDLE_*", "BUNDLER_*", "RUBYOPT", "RUBYLIB"],
      "install_env" => { "BUNDLE_GEMFILE" => "%{stage}/Gemfile", "BUNDLE_PATH" => "%{stage}/vendor/bundle", "BUNDLE_WITHOUT" => "%{without}",
                         "BUNDLE_VERSION" => "system", "BUNDLE_APP_CONFIG" => "%{stage}/.bundle-werb" },
      # downloaded .gem files, generated documentation, and what compiling left behind
      "prune" => [".bundle", ".bundle-werb", "vendor/bundle/ruby/*/cache", "vendor/bundle/ruby/*/doc", "vendor/bundle/**/*.o",
                  "vendor/bundle/**/mkmf.log", "vendor/bundle/**/gem_make.out"],
      "env" => { "RACK_ENV" => "production", "APP_ENV" => "production", "SECRET_KEY_BASE" => "%{secret}",
                 "GEM_HOME" => "%{app}/vendor/bundle/ruby/%{ruby_version}", "GEM_PATH" => "%{app}/vendor/bundle/ruby/%{ruby_version}",
                 "BUNDLE_GEMFILE" => "%{app}/Gemfile", "BUNDLE_PATH" => "%{app}/vendor/bundle", "BUNDLE_WITHOUT" => "%{without}",
                 "BUNDLE_FROZEN" => "true", "BUNDLE_VERSION" => "system", "BUNDLE_APP_CONFIG" => "%{data}/tmp/bundle" },
      "unset" => %w[BUNDLER_SETUP BUNDLE_BIN_PATH BUNDLER_VERSION RUBYOPT RUBYLIB],
      "folders" => ["tmp", "tmp/pids", "tmp/cache"],
      "checks" => [{ "file" => "Gemfile.lock", "exists" => true, "say" => "werb.rb: app.bundle needs a Gemfile and a Gemfile.lock beside it (run `bundle install` first)." }],
      # Bundler would start a gem's command as a program of its own, which on
      # Windows is a .bat file in a console window; this starts it inside Ruby.
      "aliases" => { "bundle exec ruby " => "ruby -rbundler/setup ", "bundle exec " => "ruby -rbundler/setup -S " },
      "notes" => [
        { "if" => { "contains" => { "Gemfile.lock" => "^    ruby-vips " } }, "say" => "ruby-vips looks for libvips on the user's computer when it runs; libvips is not in the package." },
        { "if" => { "contains" => { "Gemfile.lock" => "^    (mini_magick|rmagick) " } }, "say" => "This app's image gem looks for ImageMagick on the user's computer when it runs; ImageMagick is not in the package." }
      ],
      "platforms" => {
        "unix" => {
          # A Ruby built from source looks for its library where it was built.
          # RUBYLIB names it where it is now, werb_only keeps Ruby to it, and
          # an empty file stands in for the RubyGems settings of the
          # developer's own installation (Homebrew's, a distribution's).
          "env" => { "RUBYLIB" => ["%{runtime}/lib/ruby/%{ruby_version}", "%{runtime}/lib/ruby/%{ruby_version}/%{arch}"], "RUBYOPT" => "-rwerb_only" },
          "write" => {
            "runtime/lib/ruby/%{ruby_version}/rubygems/defaults/operating_system.rb" => "# Left empty by werb: this Ruby lives inside an app.\n",
            "runtime/lib/ruby/%{ruby_version}/werb_only.rb" => "root = File.expand_path(\"../../../..\", __dir__).downcase\n$LOAD_PATH.select! { |folder| File.expand_path(folder).downcase.start_with?(root) }\n"
          }
        },
        # Ruby for Windows runs from any folder, and keeps the libraries it loads beside its programs.
        "windows" => { "include" => ["bin/ruby.exe", "bin/rubyw.exe", "bin/*.dll", "bin/ruby_builtin_dlls", "lib/ruby/site_ruby"] }
      },
      "rules" => [
        { "name" => "Rack", "if" => { "files" => ["config.ru"] }, "server" => "bundle exec rackup -o 127.0.0.1 -p %{port}" },
        { "if" => { "files" => ["config.ru"], "contains" => { "Gemfile.lock" => "^    puma " }, "lacks" => { "Gemfile.lock" => "^    rackup " } },
          "server" => "bundle exec puma -b tcp://127.0.0.1:%{port}" },
        { "name" => "Hanami", "if" => { "contains" => { "config/app.rb" => "Hanami::App", "Gemfile.lock" => "^    puma " } },
          "server" => "bundle exec puma -b tcp://127.0.0.1:%{port}", "env" => { "HANAMI_ENV" => "production" },
          # Hanami keeps its generators in a gem group of their own.
          "without" => ["cli"] },
        { "if" => { "files" => ["config/puma.rb"], "contains" => { "config/app.rb" => "Hanami::App", "Gemfile.lock" => "^    puma " } },
          "server" => "bundle exec puma -C config/puma.rb -b tcp://127.0.0.1:%{port}" },
        # Without the dump: it is for the developer, and would be written into the app's own folder.
        { "if" => { "contains" => { "config/app.rb" => "Hanami::App", "Gemfile.lock" => "^    hanami-db " } }, "setup" => "bundle exec hanami db migrate --no-dump" },
        # A Hanami app reads its database's place from DATABASE_URL, so no file of the app needs editing.
        { "if" => { "contains" => { "config/app.rb" => "Hanami::App", "Gemfile.lock" => "^    hanami-db [\\s\\S]*^    sqlite3 " } },
          "env" => { "DATABASE_URL" => "sqlite://%{data_url}/production.sqlite" } },
        { "name" => "Rails", "if" => { "files" => ["bin/rails"] },
          "server" => "bin/rails server -b 127.0.0.1 -p %{port}",
          "env" => { "RAILS_ENV" => "production", "RAILS_SERVE_STATIC_FILES" => "1", "RAILS_LOG_TO_STDOUT" => "1", "BINDING" => "127.0.0.1",
                     "PIDFILE" => "%{data}/tmp/pids/server.pid", "BOOTSNAP_CACHE_DIR" => "%{data}/tmp/cache" },
          "prune" => ["tmp", "log"],
          # A Rails server makes these folders when it starts, and Puma's
          # restart plugin this file; inside an installed app neither can.
          "write" => { "app/tmp/pids/.keep" => "", "app/tmp/cache/.keep" => "", "app/tmp/sockets/.keep" => "", "app/log/.keep" => "", "app/tmp/restart.txt" => "" },
          "checks" => [
            { "file" => "config/environments/production.rb", "must_not" => "^\\s*config\\.(assume_ssl|force_ssl)\\s*=\\s*true\\b",
              "say" => "config/environments/production.rb turns on force_ssl or assume_ssl, but a bundled app is served on the user's own computer, over http. " \
                       "Write them as:\n  config.assume_ssl = ENV[\"WERB_DATA\"].nil?\n  config.force_ssl = ENV[\"WERB_DATA\"].nil?" },
            { "file" => "config/database.yml", "if" => "sqlite3", "must" => "WERB_DATA",
              "say" => "config/database.yml must keep the production database in the user's data folder, which a bundled app is given as WERB_DATA " \
                       "(the app's own folder is read-only). Under production, write:\n  database: <%= File.join(ENV.fetch(\"WERB_DATA\", \"storage\"), \"production.sqlite3\") %>" }
          ] },
        { "if" => { "files" => ["bin/rails", "config/database.yml"] }, "setup" => "bin/rails db:prepare" },
        # A Rails app serves compiled assets in production; they are compiled in the copy.
        { "if" => { "files" => ["bin/rails", "app/assets"], "contains" => { "Gemfile.lock" => "^    (propshaft|sprockets-rails|sprockets) " } },
          "install" => ["%{program} bin/rails assets:precompile"], "install_env" => { "RAILS_ENV" => "production", "SECRET_KEY_BASE_DUMMY" => "1" } }
      ]
    },

    "python" => {
      "name" => "Python",
      "match" => ["requirements.txt", "manage.py", "pyproject.toml"],
      "interpreters" => ["python*"],
      # a virtual environment in the project is the Python the project uses
      "program" => [".venv/bin/python", "venv/bin/python", ".venv/Scripts/python.exe", "python3", "python"],
      "probe" => { "prefix" => ["-c", "import sys; print(sys.base_prefix)"],
                   "python_version" => ["-c", "import sys; print('%d.%d' % sys.version_info[:2])"] },
      "runtime" => "%{prefix}",
      # Python's programs and its library, wherever this kind of installation
      # keeps them: a framework on macOS (Python, Resources), a prefix shared
      # with other things on Linux (/usr), a folder of its own on Windows.
      "include" => ["bin/python*", "lib/python%{python_version}", "lib/libpython*", "Python", "Resources", "python*.exe", "*.dll", "DLLs", "Lib"],
      # tests, caches, the graphical tools, what compiling against Python needs,
      # and whatever was installed into this Python by hand
      "exclude" => ["lib/python*/test", "lib/python*/idlelib", "lib/python*/tkinter", "lib/python*/turtledemo", "lib/python*/ensurepip",
                    "lib/python*/config-*", "lib/python*/site-packages", "lib/python*/dist-packages", "lib/python*/lib-dynload/_tkinter*",
                    "**/__pycache__", "**/*.a", "bin/python*-config", "Lib/test", "Lib/site-packages"],
      "copy" => { "runtime/bin/python" => "runtime/bin/python%{python_version}", "runtime/bin/python3" => "runtime/bin/python%{python_version}" },
      "path" => ["app/python_modules/bin", "runtime/bin", "runtime"],
      "cache" => ["python_modules"],
      "prune" => ["python_modules/**/__pycache__", "**/__pycache__"],
      "env" => { "PYTHONHOME" => "%{runtime}", "PYTHONPATH" => ["%{app}/python_modules"], "PYTHONNOUSERSITE" => "1", "PYTHONUNBUFFERED" => "1",
                 # compiled files go to the data folder, not into the app
                 "PYTHONPYCACHEPREFIX" => "%{data}/tmp/pycache" },
      "unset" => %w[PYTHONSTARTUP VIRTUAL_ENV PYTHONEXECUTABLE __PYVENV_LAUNCHER__],
      "folders" => ["tmp"],
      "ignore" => ["__pycache__", "*.pyc", ".venv", "/venv", "/python_modules", "db.sqlite3"],
      "rules" => [
        { "if" => { "files" => ["requirements.txt"] },
          "install" => ["%{program} -m pip install --disable-pip-version-check --no-warn-script-location --upgrade --target python_modules -r requirements.txt"] },
        { "name" => "Django", "if" => { "files" => ["manage.py"] }, "locate" => { "project" => "*/wsgi.py" },
          "server" => "python manage.py runserver --noreload 127.0.0.1:%{port}", "setup" => "python manage.py migrate --noinput",
          "checks" => [
            { "file" => "%{project}/settings.py", "must" => "WERB_DATA",
              "say" => "%{project}/settings.py must keep the database in the user's data folder, which a bundled app is given as WERB_DATA " \
                       "(the app's own folder is read-only). Write, for example:\n  DATABASES = {\"default\": {\"ENGINE\": \"django.db.backends.sqlite3\", " \
                       "\"NAME\": Path(os.environ.get(\"WERB_DATA\", BASE_DIR)) / \"db.sqlite3\"}}\nand take SECRET_KEY from os.environ[\"WERB_SECRET\"] and DEBUG off when WERB_DATA is set." }
          ] },
        { "if" => { "files" => ["manage.py"], "contains" => { "requirements.txt" => "^gunicorn" } },
          # with threads: a web view keeps connections open, which gunicorn's plain worker would wait on one at a time
          "server" => "python -m gunicorn %{project}.wsgi --bind 127.0.0.1:%{port} --threads 4" }
      ]
    },

    "php" => {
      "name" => "PHP",
      "match" => ["composer.json", "artisan"],
      "interpreters" => ["php*"],
      "program" => ["php"],
      "tools" => { "composer" => "composer" },
      "probe" => { "prefix" => ["-r", "echo dirname(PHP_BINARY, 2);"], "extension_dir" => ["-r", "echo ini_get('extension_dir');"] },
      "runtime" => "%{prefix}",
      "include" => ["bin/php", "bin/php.exe", "php.exe", "*.dll", "ext"],
      # extensions built as separate files, and a php.ini of the app's own: the
      # developer's names folders of the developer's computer
      "carry" => { "runtime/extensions" => "%{extension_dir}" },
      "write" => { "runtime/php.ini" => "extension_dir = \"${WERB_ROOT}/runtime/extensions\"\nsys_temp_dir = \"${WERB_DATA}/tmp\"\nsession.save_path = \"${WERB_DATA}/tmp\"\n" },
      "path" => ["runtime/bin", "runtime"],
      "cache" => ["vendor"],
      "install" => ["%{program} %{composer} install --no-dev --no-interaction --optimize-autoloader"],
      "env" => { "PHPRC" => "%{runtime}", "PHP_INI_SCAN_DIR" => "" },
      "folders" => ["tmp"],
      "ignore" => ["/vendor", "/tests"],
      "rules" => [
        { "name" => "Laravel", "if" => { "files" => ["artisan"] },
          # PHP's own server, as `artisan serve` runs it, in one process. The
          # router does what Laravel's does: a file of public/ is served as it
          # is, everything else goes to index.php.
          "server" => "php -S 127.0.0.1:%{port} -t public werb_router.php",
          "write" => { "app/werb_router.php" => "<?php\n$public = __DIR__.'/public';\n$uri = urldecode(parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH) ?? '');\n" \
                                                "if ($uri !== '/' && file_exists($public.$uri)) {\n    return false;\n}\nrequire_once $public.'/index.php';\n" },
          "setup" => "php artisan migrate --force",
          "env" => { "APP_ENV" => "production", "APP_DEBUG" => "false", "APP_KEY" => "%{key}", "APP_URL" => "http://127.0.0.1:%{port}",
                     "LOG_CHANNEL" => "stderr", "DB_CONNECTION" => "sqlite", "DB_DATABASE" => "%{data}/database.sqlite",
                     "SESSION_DRIVER" => "file", "CACHE_STORE" => "file", "QUEUE_CONNECTION" => "sync",
                     # everything Laravel writes goes to the data folder
                     "LARAVEL_STORAGE_PATH" => "%{data}/storage", "APP_SERVICES_CACHE" => "%{data}/storage/framework/services.php",
                     "APP_PACKAGES_CACHE" => "%{data}/storage/framework/packages.php", "APP_CONFIG_CACHE" => "%{data}/storage/framework/config.php",
                     "APP_ROUTES_CACHE" => "%{data}/storage/framework/routes.php", "APP_EVENTS_CACHE" => "%{data}/storage/framework/events.php" },
          "folders" => ["storage/app", "storage/framework/cache/data", "storage/framework/sessions", "storage/framework/views", "storage/logs"],
          "prune" => ["bootstrap/cache/*.php"] }
      ]
    },

    "node" => {
      "name" => "Node",
      "match" => ["package.json"],
      "interpreters" => ["node", "nodejs"],
      "program" => ["node"],
      "tools" => { "npm" => "npm" },
      "probe" => { "prefix" => ["-p", "require('path').dirname(require('path').dirname(process.execPath))"] },
      "runtime" => "%{prefix}",
      "include" => ["bin/node"],
      "path" => ["app/node_modules/.bin", "runtime/bin"],
      "cache" => ["node_modules"],
      # A Node server has no usual way to be told its address: these two
      # variables are the nearest thing, and "node ." starts what package.json names.
      "server" => "node .",
      "env" => { "NODE_ENV" => "production", "HOST" => "127.0.0.1" },
      "unset" => %w[NODE_OPTIONS NODE_PATH],
      "rules" => [
        { "if" => { "files" => ["package-lock.json"] }, "install" => ["%{program} %{npm} ci --omit=dev --no-audit --no-fund"] }
      ],
      "platforms" => {
        "windows" => { "probe" => { "prefix" => ["-p", "require('path').dirname(process.execPath)"] }, "include" => ["node.exe"], "path" => ["runtime"] }
      }
    }
  }.freeze
end
