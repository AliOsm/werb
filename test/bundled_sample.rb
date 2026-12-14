require "fileutils"

# A small web app that keeps its records in SQLite, as a bundled app
# (app.bundle): what `rake bundled:packages` builds and CI installs and runs
# on each system. It is also the smallest example of the three things such an
# app does: keep its database in WERB_DATA, create its tables in the setup
# command, and listen on 127.0.0.1.
module BundledSample
  NAME = "Werb Notes"
  IDENTIFIER = "com.example.werb.notes"

  FILES = {
    "Gemfile" => <<~TEXT,
      source "https://rubygems.org"

      gem "sinatra"
      gem "puma"
      gem "rackup"
      gem "sqlite3"
    TEXT
    "config.ru" => <<~TEXT,
      require_relative "app"

      run Sinatra::Application
    TEXT
    "database.rb" => <<~TEXT,
      require "sqlite3"

      # In the desktop app the database lives in the user's own data folder
      # (WERB_DATA); while developing it sits beside the code.
      DB = SQLite3::Database.new(File.join(ENV.fetch("WERB_DATA", __dir__), "notes.sqlite3"))
    TEXT
    "setup.rb" => <<~TEXT,
      # Run by werb after installing and after each new version (app.setup).
      require_relative "database"

      DB.execute("create table if not exists notes (id integer primary key, title text not null)")
      DB.execute("create table if not exists visits (id integer primary key, at text not null)")
      File.write(File.join(ENV.fetch("WERB_DATA", __dir__), "setups.txt"), "\#{ENV["WERB_VERSION"]} (was \#{ENV["WERB_PREVIOUS_VERSION"]})\\n", mode: "a")
    TEXT
    "app.rb" => <<~TEXT,
      require "sinatra"
      require_relative "database"

      get "/" do
        DB.execute("insert into visits (at) values (?)", [Time.now.utc.to_s])
        @notes = DB.execute("select title from notes order by id").flatten
        @visits = DB.get_first_value("select count(*) from visits")
        erb :index
      end

      post "/notes" do
        DB.execute("insert into notes (title) values (?)", [params["title"].to_s])
        redirect "/"
      end

      # What is stored, as plain text, for checks from outside the window.
      get "/notes.txt" do
        content_type "text/plain"
        root = ENV["WERB_ROOT"].to_s.downcase
        outside = $LOADED_FEATURES.select { File.absolute_path?(_1) && !_1.downcase.start_with?(root) }
        lines = ["visits=\#{DB.get_first_value("select count(*) from visits")}", "ruby=\#{RbConfig.ruby}", "env=\#{settings.environment}",
                 "loaded_from_outside_the_app=\#{outside.size} \#{outside.first(3).join(" ")}"]
        (lines + DB.execute("select title from notes order by id").flatten.map { "note=\#{_1}" }).join("\\n") + "\\n"
      end
    TEXT
    "views/index.erb" => <<~TEXT,
      <!doctype html>
      <html>
        <head>
          <meta charset="utf-8">
          <title>Notes</title>
          <style>body { font: 16px system-ui, sans-serif; max-width: 560px; margin: 48px auto; } input { font: inherit; padding: 6px 10px; }</style>
        </head>
        <body>
          <h1>Notes</h1>
          <p>Opened <%= @visits %> times. Ruby <%= RUBY_VERSION %>, running from inside the app.</p>
          <form method="post" action="/notes"><input name="title" placeholder="A note" autofocus> <input type="submit" value="Add"></form>
          <ul><% @notes.each do |title| %><li><%= Rack::Utils.escape_html(title) %></li><% end %></ul>
        </body>
      </html>
    TEXT
    "werb.rb" => <<~TEXT,
      Werb.configure do |app|
        app.name = #{NAME.inspect}
        app.identifier = #{IDENTIFIER.inspect}
        app.version = ENV.fetch("NOTES_VERSION", "1.0.0")
        app.publisher = "Werb"
        app.email = "sample@example.com"

        app.bundle true
        app.server = "bundle exec rackup -o 127.0.0.1 -p %{port}"
        app.setup = "bundle exec ruby setup.rb"
      end
    TEXT
    # None of these may reach the package.
    "log/development.log" => "a log\n",
    "tmp/cache/junk" => "junk\n",
    "test/app_test.rb" => "# a test\n",
    "notes.sqlite3" => "the developer's own database\n",
    ".env" => "SECRET=the developer's\n"
  }.freeze

  # The same notes page for Node, with no dependency and a JSON file for its
  # records (Node's own sqlite is too new for some machines): what CI bundles
  # to show that a language other than Ruby goes through the same engine.
  NODE = {
    "package.json" => "{ \"name\": \"werb-notes-node\", \"version\": \"1.0.0\", \"private\": true, \"main\": \"server.js\" }\n",
    "store.js" => <<~'TEXT',
      // In the desktop app the records live in the user's own data folder (WERB_DATA).
      const fs = require("node:fs");
      const path = require("node:path");
      const file = path.join(process.env.WERB_DATA || __dirname, "notes.json");

      exports.read = () => (fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : { notes: [], visits: 0 });
      exports.write = (data) => fs.writeFileSync(file, JSON.stringify(data));
    TEXT
    "setup.js" => <<~'TEXT',
      // Run by werb after installing and after each new version (app.setup).
      const fs = require("node:fs");
      const path = require("node:path");
      const store = require("./store");

      store.write(store.read());
      fs.appendFileSync(path.join(process.env.WERB_DATA || __dirname, "setups.txt"), `${process.env.WERB_VERSION} (was ${process.env.WERB_PREVIOUS_VERSION || ""})\n`);
    TEXT
    "server.js" => <<~'TEXT',
      const http = require("node:http");
      const store = require("./store");
      const escape = (text) => text.replace(/[&<>"]/g, (character) => `&#${character.charCodeAt(0)};`);

      http.createServer((request, response) => {
        const data = store.read();
        if (request.method === "POST" && request.url === "/notes") {
          let body = "";
          request.on("data", (chunk) => (body += chunk));
          request.on("end", () => {
            data.notes.push(new URLSearchParams(body).get("title") || "");
            store.write(data);
            response.writeHead(303, { Location: "/" }).end();
          });
        } else if (request.url === "/notes.txt") {
          // What is stored, as plain text, for checks from outside the window.
          const root = (process.env.WERB_ROOT || "").toLowerCase();
          const outside = Object.keys(require.cache).concat([process.execPath]).filter((name) => !name.toLowerCase().startsWith(root));
          response.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
          response.end([`visits=${data.visits}`, `node=${process.execPath}`, `env=${process.env.NODE_ENV}`,
            `loaded_from_outside_the_app=${outside.length} ${outside.slice(0, 3).join(" ")}`, ...data.notes.map((note) => `note=${note}`)].join("\n") + "\n");
        } else {
          data.visits += 1;
          store.write(data);
          response.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
          response.end(`<!doctype html><meta charset="utf-8"><title>Notes (Node)</title><h1>Notes, on Node ${process.versions.node}</h1>
            <p>Opened ${data.visits} times.</p><form method="post" action="/notes"><input name="title"> <input type="submit" value="Add"></form>
            <ul>${data.notes.map((note) => `<li>${escape(note)}</li>`).join("")}</ul>`);
        }
      }).listen(Number(process.env.PORT), process.env.HOST, () => console.log(`listening on ${process.env.HOST}:${process.env.PORT}`));
    TEXT
    "werb.rb" => <<~TEXT
      Werb.configure do |app|
        app.name = "Werb Notes Node"
        app.identifier = "com.example.werb.notesnode"
        app.version = ENV.fetch("NOTES_VERSION", "1.0.0")
        app.publisher = "Werb"
        app.email = "sample@example.com"

        app.bundle true
        app.setup = "node setup.js"
      end
    TEXT
  }.freeze

  def self.write(folder, files = FILES)
    files.each do |name, text|
      FileUtils.mkdir_p(File.dirname(File.join(folder, name)))
      File.write(File.join(folder, name), text)
    end
    folder
  end
end
