require "spec"
require "file_utils"
require "../src/data_dungeon"

private def with_store(&)
  dir = File.tempname("dd-schema")
  Dir.mkdir_p(dir)
  begin
    yield File.join(dir, "assets.db"), dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

private def open_store(path : String, dir : String, read_only = false) : DataDungeon::DB
  DataDungeon::DB.new(path, cache_root: File.join(dir, "store"), read_only: read_only)
end

private def stamp(path : String) : Int64
  DB.open("sqlite3://#{path}") { |raw| raw.scalar("PRAGMA user_version").as(Int64) }
end

private def set_stamp(path : String, value : Int32) : Nil
  DB.open("sqlite3://#{path}") { |raw| raw.exec("PRAGMA user_version = #{value}") }
end

private def copies(dir : String) : Array(String)
  Dir.children(dir).select(&.includes?(".before-")).sort
end

# A store made today, as 0.16.8 would have left it (schema 1): the role
# named asset_type in each table, the registrations asset_types, and the
# indexes and triggers so named.
private def as_schema_1(path : String) : Nil
  DB.open("sqlite3://#{path}") do |raw|
    DataDungeon::DB::TAG_COUNT_TRIGGER_NAMES.each { |name| raw.exec("DROP TRIGGER #{name}") }
    raw.exec("DROP INDEX idx_assets_role")
    raw.exec("DROP INDEX idx_tags_role_kv")
    %w[assets asset_tags asset_tag_counts asset_indexes roles].each do |table|
      raw.exec("ALTER TABLE #{table} RENAME COLUMN role TO asset_type")
    end
    raw.exec("ALTER TABLE roles RENAME TO asset_types")
    raw.exec("CREATE INDEX idx_assets_type ON assets(asset_type)")
    raw.exec("CREATE INDEX idx_tags_type_kv ON asset_tags(asset_type, tag_key, tag_value)")
    DataDungeon::DB::TAG_COUNT_TRIGGERS.each { |sql| raw.exec(sql.gsub(/\brole\b/, "asset_type")) }
    raw.exec("PRAGMA user_version = 1")
  end
end

# Every row of the tables that hold a role, in order.
private def role_rows(path : String, registrations : String) : Array(Array(DB::Any))
  DB.open("sqlite3://#{path}") do |raw|
    ["assets", "asset_tags", "asset_tag_counts", "asset_indexes", "asset_keys", registrations].flat_map do |table|
      raw.query_all("SELECT '#{table}', * FROM #{table} ORDER BY 2, 3, 4") { |rs| Array(DB::Any).new(rs.column_count) { rs.read } }
    end
  end
end

private def schema_names(path : String) : Array(String)
  DB.open("sqlite3://#{path}") do |raw|
    raw.query_all("SELECT name FROM sqlite_master WHERE type IN ('table', 'index') ORDER BY name", as: String)
  end
end

describe "A store's schema" do
  it "stamps a new store, with nothing to copy" do
    with_store do |path, dir|
      db = open_store(path, dir)
      db.schema.should eq DataDungeon::DB::SCHEMA
      db.copied_to.should be_nil
      db.close
      stamp(path).should eq DataDungeon::DB::SCHEMA
      copies(dir).should be_empty
    end
  end

  it "copies the database of a store it converts, then stamps it, once" do
    with_store do |path, dir|
      db = open_store(path, dir)
      db.register_type("data", pool_traits: %w[name])
      db.store("data", {"name" => "walk"}, bytes: "HIERARCHY".to_slice, filename: "walk.bvh",
        content_type: "application/octet-stream")
      db.close
      set_stamp(path, 0) # as 0.16.7 left it

      db = open_store(path, dir)
      copy = "#{path}.before-#{DataDungeon::VERSION}"
      db.copied_to.should eq copy
      db.schema.should eq DataDungeon::DB::SCHEMA
      db.close
      stamp(path).should eq DataDungeon::DB::SCHEMA
      stamp(copy).should eq 0
      DB.open("sqlite3://#{copy}") { |raw| raw.scalar("SELECT count(*) FROM assets").as(Int64) }.should eq 1

      db = open_store(path, dir)
      db.copied_to.should be_nil
      db.close
      copies(dir).should eq ["assets.db.before-#{DataDungeon::VERSION}"]
    end
  end

  it "converts a store of schema 1, where a role was a type, keeping every row" do
    with_store do |path, dir|
      db = open_store(path, dir)
      db.register_role("drop", pool_traits: %w[world view], group_traits: %w[world])
      hut = db.store("drop", {"world" => "alps", "view" => "front"}, bytes: "hut".to_slice, content_type: "image/webp",
        image: DataDungeon::ImageMeta.new(view_x: 0.0, view_y: 0.0, view_z: 1.0))
      old = db.store("drop", {"world" => "oz"}, bytes: "old".to_slice, content_type: "image/webp")
      db.retire(old.id)
      db.close
      rows = role_rows(path, "roles")
      names = schema_names(path)
      as_schema_1(path)
      role_rows(path, "asset_types").should eq rows.map { |row| row[0] == "roles" ? ["asset_types"] + row[1..] : row }
      expect_raises(DataDungeon::ReadOnlyError, /schema 1 of 2/) { open_store(path, dir, read_only: true) }

      db = open_store(path, dir)
      begin
        copy = db.copied_to.not_nil!
        stamp(copy).should eq 1
        schema_names(copy).should contain "asset_types"
        db.schema.should eq 2
        role_rows(path, "roles").should eq rows
        schema_names(path).should eq names
        db.get("drop", {"world" => "alps", "view" => "front"}).not_nil!.id.should eq hut.id
        db.roles.should eq({"drop" => 1})
        db.roles(retired: true).should eq({"drop" => 1})
        db.view_counts("drop").should eq({"front" => 1})

        # The triggers count by role again.
        db.store("drop", {"world" => "alps", "view" => "back"}, bytes: "barn".to_slice, content_type: "image/webp")
        db.tag_values("drop", "world").should eq({"alps" => 2})
        db.connection.query_all("PRAGMA foreign_key_check") { |rs| rs.read(DB::Any) }.should be_empty
        db.connection.scalar("PRAGMA integrity_check").should eq "ok"
      ensure
        db.close
      end
      stamp(path).should eq 2
    end
  end

  it "never overwrites a copy" do
    with_store do |path, dir|
      open_store(path, dir).close
      first = "#{path}.before-#{DataDungeon::VERSION}"
      File.write(first, "an earlier copy")
      set_stamp(path, 0)

      db = open_store(path, dir)
      db.copied_to.should eq "#{first}-2"
      db.close
      File.read(first).should eq "an earlier copy"
      copies(dir).size.should eq 2
    end
  end

  it "refuses a store a newer DataDungeon converted, and leaves it as it is" do
    with_store do |path, dir|
      open_store(path, dir).close
      newer = DataDungeon::DB::SCHEMA + 1
      set_stamp(path, newer)

      expect_raises(DataDungeon::NewerStoreError, /schema #{newer}/) { open_store(path, dir) }
      expect_raises(DataDungeon::NewerStoreError) { open_store(path, dir, read_only: true) }
      stamp(path).should eq newer
      copies(dir).should be_empty
    end
  end

  it "reads the schema as it is when read-only" do
    with_store do |path, dir|
      open_store(path, dir).close
      db = open_store(path, dir, read_only: true)
      db.schema.should eq DataDungeon::DB::SCHEMA
      db.close

      set_stamp(path, 0) # unstamped, but in today's layout: read as before
      db = open_store(path, dir, read_only: true)
      db.schema.should eq 0
      db.close
      stamp(path).should eq 0
      copies(dir).should be_empty
    end
  end
end
