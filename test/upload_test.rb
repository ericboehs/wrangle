# frozen_string_literal: true

require "test_helper"

# Uploads send a local file to a website, so the path rules are tested first and on their own. The
# transfer tests then hold the protocol still against the fake bridge.
class UploadTest < Minitest::Test
  def setup
    @tmpdir = Dir.mktmpdir("wrangle-upload")
  end

  def teardown
    FileUtils.remove_entry(@tmpdir) if @tmpdir && File.directory?(@tmpdir)
  end

  def write_file(name, content = "hello")
    path = File.join(@tmpdir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, content)
    path
  end

  def facts(path, accept: nil, multiple: false, home: @tmpdir)
    Wrangle::Upload.prepare({ "accept" => accept, "multiple" => multiple }, [path], home:)
  end

  def test_a_plain_file_reports_its_real_path_name_size_and_mime
    path = write_file("clip.mp4", "1234567890")
    prepared = facts(path).first

    assert_equal File.realpath(path), prepared[:path]
    assert_equal "clip.mp4", prepared[:name]
    assert_equal 10, prepared[:size]
    assert_equal "video/mp4", prepared[:mime]
  end

  def test_missing_empty_directory_and_unreadable_files_are_refused
    empty = write_file("empty.txt", "")
    assert_raises(ArgumentError) { facts(empty) }
    assert_match(/empty/, assert_raises(ArgumentError) { facts(empty) }.message)
    assert_match(/does not exist/, assert_raises(ArgumentError) { facts(File.join(@tmpdir, "nope.txt")) }.message)
    assert_match(/regular file/, assert_raises(ArgumentError) { facts(@tmpdir) }.message)

    locked = write_file("locked.txt", "data")
    File.chmod(0o000, locked)
    skip "running as root can read mode 000 files" if File.readable?(locked)
    assert_match(/not readable/, assert_raises(ArgumentError) { facts(locked) }.message)
  ensure
    File.chmod(0o600, locked) if locked && File.exist?(locked)
  end

  def test_hidden_files_directories_and_symlinks_to_them_are_refused
    hidden = write_file(".env", "TOKEN=value")
    assert_match(/hidden/, assert_raises(ArgumentError) { facts(hidden) }.message)

    hidden_dir = write_file(".ssh/id_ed25519", "key")
    assert_match(/hidden/, assert_raises(ArgumentError) { facts(hidden_dir) }.message)

    link = File.join(@tmpdir, "innocent.txt")
    File.symlink(hidden, link)
    assert_match(/hidden/, assert_raises(ArgumentError) { facts(link) }.message)
  end

  def test_library_is_refused_except_mobile_documents
    library = write_file("Library/Application Support/app/data.txt")
    assert_match(%r{~/Library}, assert_raises(ArgumentError) { facts(library) }.message)

    icloud = write_file("Library/Mobile Documents/com~apple~CloudDocs/note.txt")
    assert_equal "note.txt", facts(icloud).first[:name]
  end

  def test_key_and_credential_types_are_refused_by_name
    %w[server.pem tls.key cert.p12 login.keychain-db id_rsa].each do |name|
      path = write_file(name, "not really a key")
      error = assert_raises(ArgumentError, name) { facts(path) }
      assert_match(/key|credential/, error.message)
    end
  end

  def test_accept_filters_by_extension_mime_and_wildcard
    pdf = write_file("report.pdf", "pdf")
    image = write_file("photo.png", "png")
    text = write_file("notes.txt", "text")

    assert_equal "report.pdf", facts(pdf, accept: ".pdf,image/*").first[:name]
    assert_equal "photo.png", facts(image, accept: ".pdf,image/*").first[:name]
    error = assert_raises(ArgumentError) { facts(text, accept: ".pdf,image/*") }
    assert_match(%r{accepts only \.pdf,image/\*}, error.message)
    assert_match(/notes\.txt/, error.message)
  end

  def test_multiple_files_need_an_input_that_accepts_them
    one = write_file("one.txt", "1")
    two = write_file("two.txt", "2")

    assert_raises(ArgumentError) do
      Wrangle::Upload.prepare({ "multiple" => false }, [one, two], home: @tmpdir)
    end
    assert_equal 2, Wrangle::Upload.prepare({ "multiple" => true }, [one, two], home: @tmpdir).length
    assert_match(/at least one --file/, assert_raises(ArgumentError) do
      Wrangle::Upload.prepare({}, [], home: @tmpdir)
    end.message)
  end

  def test_the_total_size_limit_has_a_clear_error
    huge = File.join(@tmpdir, "huge.bin")
    File.binwrite(huge, "x")
    File.truncate(huge, Wrangle::Upload::MAX_BYTES + 1)
    error = assert_raises(ArgumentError) { facts(huge) }

    assert_match(/too large/, error.message)
    assert_match(/128 MiB/, error.message)
  end
end

class UploadActionTest < Minitest::Test
  parallelize_me!
  include BridgeHelpers

  UPLOAD = {
    "id" => "u1", "kind" => "upload", "node" => 1, "role" => "file",
    "label" => "Upload video [accept: video/*] [multiple]", "accept" => "video/*", "multiple" => true
  }.freeze

  def upload_session(**config)
    dedicated(extra_actions: [UPLOAD], **config)
  end

  def test_upload_streams_chunks_through_the_bridge_and_reports_what_the_input_took
    content = "a" * (Wrangle::Upload::CHUNK_BYTES + 123)
    path = File.join(@tmpdir, "clip.mp4")
    File.binwrite(path, content)
    session = upload_session
    page = session.observe
    action = find(page, UPLOAD["label"])

    result = session.act(action, page, files: [path])

    assert_equal "u1", result["executed"]
    assert_equal "clip.mp4", result.dig("upload", "files", 0, "name")
    assert_equal content.bytesize, result.dig("upload", "files", 0, "size")
    assert result.dig("upload", "accepted")
    ops = page_ops.select { |op| op["op"].to_s.start_with?("upload_") }
    assert_equal(%w[upload_begin upload_chunk upload_chunk upload_finish], ops.map { |op| op["op"] })
    assert_empty(page_ops.select { |op| op["op"] == "act" })
    sent = ops.select { |op| op["op"] == "upload_chunk" }.map { |op| op["data"].unpack1("m0") }.join
    assert_equal content, sent
    assert_equal(2, ops.count { |op| op["op"] == "upload_chunk" })
    # Uploads do not raise the window or bring Safari forward.
    evals = traced("eval").select { |request| JSON.parse(request["payload"])["op"].to_s.start_with?("upload_") }
    assert(evals.none? { |request| request.dig("scope", "raise") == true })
  end

  def test_upload_aborts_the_pending_chunks_when_a_chunk_is_refused
    path = File.join(@tmpdir, "clip.mp4")
    File.binwrite(path, "a" * 1024)
    session = upload_session(upload_fail_chunk: true)
    page = session.observe

    error = assert_raises(Wrangle::BridgeError) { session.act(find(page, UPLOAD["label"]), page, files: [path]) }

    assert_match(/stopped accepting upload chunks/, error.message)
    ops = page_ops.map { |op| op["op"] }
    assert_includes ops, "upload_abort"
    refute_includes ops, "upload_finish"
  end

  def test_upload_refuses_the_wrong_ref_accept_mismatch_and_missing_files
    path = File.join(@tmpdir, "notes.txt")
    File.binwrite(path, "notes")
    session = upload_session
    page = session.observe

    assert_match(/only for a Safari upload/, assert_raises(ArgumentError) do
      session.act(find(page, "Find stays"), page, files: [path])
    end.message)
    assert_match(%r{accepts only video/\*}, assert_raises(ArgumentError) do
      session.act(find(page, UPLOAD["label"]), page, files: [path])
    end.message)
    assert_match(/at least one --file/, assert_raises(ArgumentError) do
      session.act(find(page, UPLOAD["label"]), page)
    end.message)
    assert_match(/hidden/, assert_raises(ArgumentError) do
      hidden = File.join(@tmpdir, ".env")
      File.binwrite(hidden, "x")
      session.act(find(page, UPLOAD["label"]), page, files: [hidden])
    end.message)
    assert_empty(page_ops.select { |op| op["op"].to_s.start_with?("upload_") })
  end

  def test_a_multiple_input_takes_several_files_in_one_upload
    one = File.join(@tmpdir, "one.mp4")
    two = File.join(@tmpdir, "two.mp4")
    File.binwrite(one, "one")
    File.binwrite(two, "two")
    session = upload_session
    page = session.observe

    result = session.act(find(page, UPLOAD["label"]), page, files: [one, two])

    assert_equal(%w[one.mp4 two.mp4], result.dig("upload", "files").map { |file| file["name"] })
    ops = page_ops.select { |op| op["op"].to_s.start_with?("upload_") }
    assert_equal([0, 1], ops.select { |op| op["op"] == "upload_chunk" }.map { |op| op["file"] })
    assert_equal(1, ops.count { |op| op["op"] == "upload_finish" })
  end
end
