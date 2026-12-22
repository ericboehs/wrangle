# frozen_string_literal: true

require "test_helper"
require "wrangle/secrets"
require "wrangle/secret_copy"
require "wrangle/secret_masking"
require "wrangle/secret_redacting"
require "wrangle/session_server"
require "wrangle/desktop_session_protocol"
require "wrangle/event_log"

# Secrets an agent can see on screen reach it only as placeholders: in every reply, in what deciders
# are sent, in the audit log and in screenshots; copy_secret moves the value without returning it.
class SecretsTest < Minitest::Test
  OPENAI = "sk-proj-Ab3dEf9hIj2KlMn0PqRs7TuVwXyZ01234"
  GITHUB = "ghp_1234567890abcdefghijABCDEFGHIJklmn"

  # --- detection ----------------------------------------------------------------------------------

  def test_known_formats_random_tokens_and_labelled_keys_are_found
    assert_equal [OPENAI], Wrangle::Secrets.find("Your new key: #{OPENAI}")
    assert_equal [GITHUB], Wrangle::Secrets.find("token #{GITHUB} created")
    assert_equal ["AKIAIOSFODNN7EXAMPLE"], Wrangle::Secrets.find("AKIAIOSFODNN7EXAMPLE")
    hex = "3f9a1c0b2d4e6f8a1b3c5d7e9f0a2b4c"

    assert_equal [hex], Wrangle::Secrets.find("API key: #{hex}")
    assert_equal ["Qm9Ld2xpZ2h0aW5nX2F2Ry4Tz8Kp3Vb7Nw"], Wrangle::Secrets.find("x Qm9Ld2xpZ2h0aW5nX2F2Ry4Tz8Kp3Vb7Nw y")
    pem = "-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----"

    assert_equal [pem], Wrangle::Secrets.find("key:\n#{pem}")
  end

  def test_ordinary_identifiers_are_left_alone
    ["commit 3f9a1c0b2d4e6f8a1b3c5d7e9f0a2b4c6d8e0f1a merged", "see very-long-article-slug-about-things",
     "b57c8cbb11a6d3f0e9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c8d7e6", "request 550e8400-e29b-41d4-a716-446655440000",
     "Token for CI:\nCommit 3f9a1c0b2d4e6f8a1b3c5d7e9f0a2b4c6d8e0f1a is not a secret.",
     "short", nil, 42].each { |text| assert_empty Wrangle::Secrets.find(text), text.inspect }
  end

  # --- the vault ----------------------------------------------------------------------------------

  def test_the_vault_gives_each_value_one_stable_placeholder_and_hands_it_back_only_by_handle
    vault = Wrangle::Secrets::Vault.new
    redacted = vault.redact({ "text" => "a #{OPENAI} b #{OPENAI}", "list" => ["#{GITHUB}!"], "n" => 3 })

    refute_includes redacted.to_s, OPENAI
    refute_includes redacted.to_s, GITHUB
    assert_equal 2, redacted["text"].scan("⟦secret 1 · 41 chars").length
    assert_match(/\A⟦secret 2 · 38 chars · sha [0-9a-f]{6}⟧!\z/, redacted["list"].first)
    assert_equal 3, redacted["n"]
    assert_equal OPENAI, vault.value("1")
    assert_equal OPENAI, vault.value("secret 1")
    assert_equal GITHUB, vault.value(redacted["list"].first[/⟦.*⟧/])
    assert_nil vault.value("3")
    assert_equal({ "handle" => 1, "chars" => 41, "sha" => Digest::SHA256.hexdigest(OPENAI)[0, 6] }, vault.receipt("1"))
  end

  def test_scrub_keeps_only_the_length
    assert_equal({ "note" => "used ⟦secret · 41 chars⟧" }, Wrangle::Secrets.scrub({ "note" => "used #{OPENAI}" }))
  end

  def test_the_audit_log_never_records_a_secret
    Dir.mktmpdir do |dir|
      log = Wrangle::EventLog.new(session: "t", root: dir)
      log.record("note", "detail" => "leaked #{GITHUB}")

      refute_includes File.read(log.path), GITHUB
      assert_includes File.read(log.path), "⟦secret · 38 chars⟧"
    end
  end

  # --- replies --------------------------------------------------------------------------------------

  class FakePage
    def initialize(text) = @text = text
    def observe = { "url" => "https://keys.test/", "title" => "Keys", "text" => @text, "actions" => [] }
    def read(offset:, limit:) = { "text" => @text[offset, limit], "offset" => offset, "total" => @text.length }
  end

  def test_safari_replies_carry_placeholders_never_the_key
    server = Wrangle::SessionServer.new("/tmp/unused.sock", {}, session: FakePage.new("Created: #{OPENAI}"))
    observed = server.send(:dispatch, { "op" => "text" })
    full = server.send(:dispatch, { "op" => "text", "full" => true })

    [observed, full].each do |reply|
      assert reply["ok"]
      refute_includes reply.to_s, OPENAI
      assert_includes reply.to_s, "⟦secret 1 · 41 chars"
    end
  end

  def test_copy_secret_moves_the_value_to_the_clipboard_and_returns_only_a_receipt
    Dir.mktmpdir do |dir|
      clipboard = File.join(dir, "clip")
      fake = File.join(dir, "copy")
      File.write(fake, "#!/bin/sh\ncat > #{clipboard}\necho copied\n")
      File.chmod(0o700, fake)
      server = Wrangle::SessionServer.new("/tmp/unused.sock", {}, session: FakePage.new("Created: #{OPENAI}"))
      server.send(:dispatch, { "op" => "text" })

      with_env("WRANGLE_CLIPBOARD_COMMAND" => fake) do
        reply = server.send(:dispatch, { "op" => "copy_secret", "handle" => "1" })

        assert reply["ok"], reply.inspect
        assert_equal({ "handle" => 1, "chars" => 41, "sha" => Digest::SHA256.hexdigest(OPENAI)[0, 6],
                       "copied" => true, "clears_after" => 60 }, reply["value"])
        refute_includes reply.to_s, OPENAI
        assert_equal OPENAI, File.read(clipboard)

        missing = server.send(:dispatch, { "op" => "copy_secret", "handle" => "9" })

        refute missing["ok"]
        assert_match(/No secret "9"/, missing["error"])
      end
    end
  end

  class FakeDesktop
    include Wrangle::DesktopSessionProtocol

    def handle(_request) = { "candidates" => [{ "label" => "Token #{GITHUB}" }] }
    def log_refusal(*) = nil
  end

  def test_desktop_replies_carry_placeholders_never_the_key
    reply = FakeDesktop.new.send(:dispatch, { "op" => "observe" })

    refute_includes reply.to_s, GITHUB
    assert_match(/Token ⟦secret 1 · 38 chars/, reply["value"]["candidates"].first["label"])
  end

  # --- deciders -------------------------------------------------------------------------------------

  class Recorder
    attr_reader :seen

    def choose(**question)
      @seen = question
      :answer
    end

    def capabilities = :caps
  end

  def test_a_decider_sees_placeholders_but_keeps_its_keys_and_images
    vault = Wrangle::Secrets::Vault.new
    provider = Recorder.new
    wrapped = Wrangle::SecretRedacting.wrap(provider, vault)

    assert_equal :answer, wrapped.choose(state: { "text" => OPENAI }, criteria: { "a1" => "Copy #{OPENAI}" },
                                         name: "action", assets: { "screen" => OPENAI })
    refute_includes provider.seen[:state].to_s, OPENAI
    assert_equal ["a1"], provider.seen[:criteria].keys
    assert_equal OPENAI, provider.seen[:assets]["screen"], "images are masked before they get here"
    assert_equal :caps, wrapped.capabilities
    assert_same wrapped, Wrangle::SecretRedacting.wrap(wrapped, vault)
    assert_nil Wrangle::SecretRedacting.wrap(nil, vault)
  end

  # --- screenshots ----------------------------------------------------------------------------------

  class Masker
    include Wrangle::SecretMasking

    attr_reader :vault

    def initialize(vault) = @vault = vault
  end

  def test_ocr_masks_lines_holding_a_known_secret_even_misread_or_anything_key_like
    vault = Wrangle::Secrets::Vault.new
    vault.redact(OPENAI)
    masker = Masker.new(vault)
    box = { "x" => 1, "y" => 2, "w" => 30, "h" => 10 }
    misread = "#{OPENAI[0, 18]}l#{OPENAI[19..]}" # one character read wrong
    known = masker.send(:ocr_mask, { "text" => "Key: #{misread}", "box" => box }, vault.values)
    looks = masker.send(:ocr_mask, { "text" => "token #{GITHUB}", "box" => box }, vault.values)

    assert_equal({ "ref" => 1, "mask" => true, "x" => 1, "y" => 2, "w" => 30, "h" => 10 }, known)
    assert_equal 0, looks["ref"], "not in the vault, still covered"
    assert_nil masker.send(:ocr_mask, { "text" => "Settings", "box" => box }, vault.values)
  end

  def test_ocr_unavailable_masks_nothing_rather_than_failing_the_picture
    needs_swift
    masker = Masker.new(Wrangle::Secrets::Vault.new)

    assert_equal 0, masker.send(:mask_by_ocr, "/nonexistent.png")
  end

  def test_mask_boxes_keep_their_flag_through_clipping
    box = { "ref" => 2, "x" => -5, "y" => 0, "w" => 15, "h" => 10, "mask" => true }

    assert_equal({ "ref" => 2, "x" => 0.0, "y" => 0.0, "w" => 10.0, "h" => 10.0, "mask" => true },
                 Wrangle::Annotator.clip(box, 100, 100))
  end

  private

  def with_env(values)
    saved = values.keys.to_h { [_1, ENV.fetch(_1, nil)] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    saved.each { |key, value| ENV[key] = value }
  end
end
