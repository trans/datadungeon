require "spec"
require "file_utils"
require "../src/data_dungeon/semantic"
require "../src/data_dungeon/http"

private def with_db(name : String, &)
  dir = File.tempname(name)
  Dir.mkdir_p(dir)
  db = DataDungeon::DB.new(File.join(dir, "assets.db"), cache_root: File.join(dir, "store"))
  db.register_role("drop", pool_traits: %w[world], embed: %w[description])
  yield db, dir
ensure
  db.try(&.close)
  FileUtils.rm_rf(dir) if dir
end

private def answer(api, method : String, path : String, body : String? = nil,
                   headers = HTTP::Headers{"Authorization" => "Bearer w"}) : HTTP::Client::Response
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  api.call(HTTP::Server::Context.new(HTTP::Request.new(method, path, headers, body), response))
  response.close
  HTTP::Client::Response.from_io(io.rewind)
end

private def upload(api, asset, bytes : String) : HTTP::Client::Response
  io = IO::Memory.new
  form = HTTP::FormData::Builder.new(io)
  form.file("file", IO::Memory.new(bytes), HTTP::FormData::FileMetadata.new(filename: "note.txt"),
    HTTP::Headers{"Content-Type" => "text/plain"})
  form.field("asset", asset.to_json)
  form.finish
  answer(api, "POST", "/assets", io.to_s,
    HTTP::Headers{"Content-Type" => form.content_type, "Authorization" => "Bearer w"})
end

describe "An asset's role" do
  it "is optional: an asset with none has no key, and is found by its tags and listings" do
    with_db("dd-role-none") do |db|
      hut = db.store("drop", {"world" => "alps"}, bytes: "hut".to_slice, content_type: "image/webp")
      note = db.store({"world" => "alps", "kind" => "note"}, bytes: "note".to_slice, content_type: "text/plain")
      bare = db.store(bytes: "bare".to_slice, content_type: "text/plain")

      {note.role, note.key, note.asset_type}.should eq({nil, nil, ""})
      bare.role.should be_nil
      {hut.role, hut.key, hut.asset_type}.should eq({"drop", "drop.alps", "drop"})
      db.find_asset_by_id(note.id).not_nil!.role.should be_nil
      db.load_tags(note.id).should eq({"world" => "alps", "kind" => "note"}) # as given: no traits

      db.roles.should eq({"drop" => 1})
      db.asset_types.should eq db.roles
      db.list_assets(DataDungeon::DB::NO_ROLE).map(&.id).should eq [bare.id, note.id]
      db.count_assets(DataDungeon::DB::NO_ROLE).should eq 2
      db.list_assets(DataDungeon::DB::NO_ROLE, {"world" => "alps"}).map(&.id).should eq [note.id]
      db.list_assets.size.should eq 3
      db.list_assets(q: "note").map(&.id).should eq [note.id]
      db.tag_keys(DataDungeon::DB::NO_ROLE).should eq({"kind" => 1, "world" => 1})
      db.tag_values(DataDungeon::DB::NO_ROLE, "world").should eq({"alps" => 1})
      db.list_assets("drop").map(&.id).should eq [hut.id]

      # Bytes stored again with no role are the same asset, or refused.
      db.store({"world" => "alps", "kind" => "note"}, bytes: "note".to_slice, content_type: "text/plain").id.should eq note.id
      expect_raises(DataDungeon::AlreadyStored) do
        db.store({"world" => "oz"}, bytes: "note".to_slice, content_type: "text/plain")
      end
      # The same bytes may have a role too: that's another asset.
      db.store("drop", {"world" => "alps"}, bytes: "note".to_slice, content_type: "text/plain").id.should_not eq note.id

      db.update_asset(note.id, tags: {"world" => "oz"})
      db.load_tags(note.id).should eq({"world" => "oz"})
      db.tag_values(DataDungeon::DB::NO_ROLE, "world").should eq({"oz" => 1})

      expect_raises(ArgumentError, /role is drop, #{note.id}'s none/) { db.supersede(hut.id, note.id) }
      db.retire(bare.id)
      db.prune(DataDungeon::DB::NO_ROLE).should eq 1
      db.find_asset_by_id(bare.id).should be_nil
      expect_raises(ArgumentError, /isn't one/) { db.rename_type(DataDungeon::DB::NO_ROLE, "drop") }
      expect_raises(ArgumentError, /isn't one/) { db.rename_type("", "drop") }
      DataDungeon::DB::STANDARD_ROLES.none? { |role| role.name == DataDungeon::DB::NO_ROLE }.should be_true
    end
  end

  it "keeps its old name: asset_type, register_type, store_asset(asset_type:), search(asset_type:)" do
    with_db("dd-role-old-names") do |db|
      db.register_type("speech", pool_traits: %w[line])
      by_name = db.store(asset_type: "speech", tags: {"line" => "hi"}, bytes: "hi".to_slice, content_type: "audio/ogg")
      by_name.role.should eq "speech"
      id = db.store_asset(asset_type: "speech", media: "audio", content_type: "audio/ogg", file_path: "/tmp/elsewhere.ogg")
      db.find_asset_by_id(id).not_nil!.role.should eq "speech"
      db.store_asset(nil, "text", "text/plain", "/tmp/elsewhere.txt").try { |own| db.find_asset_by_id(own).not_nil!.role }.should be_nil
      JSON.parse(by_name.to_json).as_h.select("role", "asset_type").should eq({"role" => "speech", "asset_type" => "speech"})
      JSON.parse(db.store(bytes: "x".to_slice, content_type: "text/plain").to_json).as_h
        .select("role", "asset_type").should eq({"role" => nil, "asset_type" => ""})
    end
  end

  it "isn't embedded when there's none" do
    with_db("dd-role-embed") do |db|
      index = DataDungeon::SemanticIndex.new(db, service: "mock", chunking_max_tokens: 50)
      hut = db.store("drop", bytes: "hut".to_slice, content_type: "image/webp", description: "A mountain hut")
      note = db.store(bytes: "note".to_slice, content_type: "text/plain", description: "A mountain hut")
      index.process_queue.should eq 1
      index.search("mountain hut", min_score: 0.0).map(&.asset.id).should eq [hut.id]
      index.index_asset(note.id).should be_false
    end
  end

  it "is optional over HTTP: an upload without one, role= and type=, and none" do
    with_db("dd-role-http") do |db|
      api = DataDungeon::API.new(db, write_token: "w")
      response = upload(api, {tags: {"world" => "alps"}}, "a note")
      response.status_code.should eq 200
      asset = JSON.parse(response.body)["asset"]
      {asset["role"].raw, asset["key"]?}.should eq({nil, nil})
      note = asset["id"].as_i64
      upload(api, {role: "drop", tags: {"world" => "alps"}}, "a hut").status_code.should eq 200
      upload(api, {type: "drop", tags: {"world" => "oz"}}, "a field").status_code.should eq 200
      upload(api, {role: nil}, "bare").status_code.should eq 200
      upload(api, {role: "drop", type: "speech"}, "both").status_code.should eq 400

      listed = ->(query : String) {
        JSON.parse(answer(api, "GET", "/assets?#{query}").body)["assets"].as_a.map(&.["asset"]["id"].as_i64)
      }
      listed.call("role=none&tag.world=alps").should eq [note]
      listed.call("role=none").size.should eq 2
      listed.call("role=drop").size.should eq 2
      listed.call("type=drop").should eq listed.call("role=drop")
      JSON.parse(answer(api, "GET", "/types/none/tags").body).should eq JSON.parse(%({"world": 1}))
      JSON.parse(answer(api, "GET", "/types").body).as_a.map(&.["name"].as_s).should eq ["drop"]
      vocabulary = JSON.parse(answer(api, "GET", "/vocabulary").body)
      vocabulary["roles"].should eq vocabulary["types"]
      answer(api, "POST", "/maintenance/prune", %({"role": "none"})).status_code.should eq 200
      answer(api, "POST", "/maintenance/prune", "{}").status_code.should eq 400
    end
  end
end
