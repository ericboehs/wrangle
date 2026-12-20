# frozen_string_literal: true

require "test_helper"
require_relative "fixtures/fake_cdp"

# The CDP bridge is a transport, so these tests are about the wire rather than the page: the HTTP
# requests that manage targets, the WebSocket handshake and framing, and the rule that a mutation is
# never re-sent. The fake on the other end of a real Unix socket answers with canned replies, because
# everything worth checking here — a masked frame, a message in two pieces, a target that vanished —
# only exists at that boundary.
#
# The one rule with teeth is the never-re-dispatch group: an act whose runtime vanished may have been
# delivered, so it is reported as a lost epoch and left to be read back.
class CdpBridgeTest < Minitest::Test
  parallelize_me!

  def setup
    super
    @tmpdir = Dir.mktmpdir("wcdp")
    @socket = File.join(@tmpdir, "cdp.sock")
    @bridges = []
    @servers = []
  end

  def teardown
    @bridges.each(&:close)
    @servers.each(&:stop)
    FileUtils.remove_entry(@tmpdir) if @tmpdir && File.directory?(@tmpdir)
    super
  end

  def server(**config)
    FakeCdp.new(listen: @socket, **config).start.tap { |made| @servers << made }
  end

  def tcp_server(**config)
    FakeCdp.new(tcp: true, **config).start.tap { |made| @servers << made }
  end

  def bridge(endpoint: @socket, **config)
    Wrangle::CdpBridge.new(endpoint: endpoint, request_timeout: 5, startup_timeout: 5, **config).tap do |made|
      @bridges << made
    end
  end

  # A session that has opened its own target, which is what every page request needs.
  def opened(fake = nil, **config)
    server(**config) unless fake
    made = bridge
    made.start
    made.request("open", url: "https://fixture.test/new", load_timeout: 2)
    made
  end

  def scope(id = "TARGET-NEW-1") = { "window_id" => id }

  def http_paths(fake) = fake.requests.map { |request| request["path"] }
  def commands(fake, method) = fake.commands.select { |command| command["method"] == method }

  def evaluations(fake, needle)
    commands(fake, "Runtime.evaluate").select { |command| command.dig("params", "expression").to_s.include?(needle) }
  end

  def handshakes_to(fake, path) = fake.handshakes.count { |shake| shake["path"] == path }

  def acked_close?(fake) = fake.frames.any? { |frame| frame["opcode"] == 0x8 && frame["masked"] }

  # --- reaching the endpoint ---------------------------------------------------------------------

  # Starting is one GET, and it is the request that proves the socket is a DevTools endpoint rather
  # than merely a socket.
  def test_starting_reads_the_browser_version_over_http
    fake = server

    assert_equal 1, bridge.start

    assert_equal ["/json/version"], http_paths(fake)
    assert_equal "GET", fake.requests.first["method"]
    assert_equal "localhost", fake.requests.first["headers"]["host"]
  end

  def test_a_tcp_endpoint_is_spoken_to_the_same_way
    fake = tcp_server

    assert_equal(["TARGET-A"], bridge(endpoint: fake.endpoint).request("windows")["windows"].map { |w| w["window_id"] })
  end

  def test_an_endpoint_that_nothing_is_listening_on_says_so
    error = assert_raises(Wrangle::BridgeError) { bridge(endpoint: File.join(@tmpdir, "absent.sock")).start }

    assert_match(/Could not reach the Chrome DevTools endpoint/, error.message)
    assert_match(/absent\.sock/, error.message)
  end

  def test_an_endpoint_that_is_not_an_endpoint_is_a_usage_error
    assert_raises(ArgumentError) { Wrangle::CdpBridge.new(endpoint: "") }
    assert_raises(ArgumentError) { Wrangle::CdpBridge.new(endpoint: "not-an-endpoint") }
  end

  def test_http_and_unix_endpoints_are_understood
    assert_equal "/tmp/chrome.sock", Wrangle::Cdp::Endpoint.new("/tmp/chrome.sock").to_s
    assert_equal "127.0.0.1:9222", Wrangle::Cdp::Endpoint.new("http://127.0.0.1:9222").to_s
    assert_equal "127.0.0.1:9222", Wrangle::Cdp::Endpoint.new("127.0.0.1:9222").to_s
  end

  def test_a_closed_bridge_stops_accepting_requests
    made = opened
    made.close

    refute_predicate made, :running?
    assert_raises(Wrangle::BridgeError) { made.evaluate(scope, { "op" => "observe" }) }
    assert_raises(Wrangle::BridgeError) { made.request("windows") }
  end

  # --- window ops are target ops -----------------------------------------------------------------

  def test_listing_windows_reports_page_targets_with_opt_in_titles
    fake = server
    made = bridge

    listed = made.request("windows")["windows"]
    assert_equal(["TARGET-A"], listed.map { |window| window["window_id"] })
    assert_equal 1, listed.first["tabs"]
    assert_nil listed.first["display"]
    refute listed.first.key?("url"), "a URL identifies a tab to its owner, so it is opt-in"

    titled = made.request("windows", titles: true)["windows"].first
    assert_equal "Fixture A", titled["title"]
    assert_equal "https://fixture.test/a", titled["url"]
    assert_includes http_paths(fake), "/json/list"
  end

  # `open` is: create a target, connect to it, navigate it, and wait for the document.
  def test_opening_a_target_creates_navigates_and_reports_the_target_id
    fake = server
    made = bridge

    info = made.request("open", url: "https://fixture.test/new", load_timeout: 2)

    assert_equal "TARGET-NEW-1", info["window_id"]
    assert_equal 1, info["tab_index"]
    assert_equal "https://fixture.test/new", info["url"]
    assert_nil info["bounds"]
    assert_equal "PUT", fake.requests.find { |request| request["path"].start_with?("/json/new") }["method"]
    assert_equal(["/devtools/page/TARGET-NEW-1"], fake.handshakes.map { |shake| shake["path"] })
    assert_equal "https://fixture.test/new", commands(fake, "Page.navigate").last.dig("params", "url")
    assert_includes commands(fake, "Runtime.evaluate").map { |command| command.dig("params", "expression") },
                    Wrangle::CdpBridge::READY
  end

  def test_opening_a_url_chrome_refuses_is_reported_rather_than_waited_out
    server(navigate_error: "net::ERR_NAME_NOT_RESOLVED")

    error = assert_raises(Wrangle::BridgeCallError) do
      bridge.request("open", url: "https://nope.invalid/", load_timeout: 2)
    end

    assert_equal "open_failed", error.code
    assert_match(/ERR_NAME_NOT_RESOLVED/, error.message)
  end

  # A target open created but could not hand over is nobody's to close, so open closes it itself.
  def test_a_failed_open_closes_the_target_it_created
    fake = server(navigate_error: "net::ERR_FAILED")
    assert_raises(Wrangle::BridgeCallError) { bridge.request("open", url: "https://fixture.test/", load_timeout: 2) }

    assert_includes http_paths(fake), "/json/close/TARGET-NEW-1"
  end

  def test_attaching_reports_the_target_id_and_its_page
    fake = server
    info = bridge.request("attach", window_id: "TARGET-A")

    assert_equal "TARGET-A", info["window_id"]
    assert_equal "https://fixture.test/a", info["url"]
    assert_includes http_paths(fake), "/json/list"
  end

  def test_attaching_without_a_target_id_is_a_usage_error
    server
    error = assert_raises(Wrangle::BridgeCallError) { bridge.request("attach") }

    assert_equal "usage", error.code
  end

  def test_attaching_to_a_target_that_vanished_is_a_lost_scope
    server
    error = assert_raises(Wrangle::BridgeCallError) { bridge.request("attach", window_id: "GONE") }

    assert_equal "window_gone", error.code
    assert error.scope?
  end

  # --- the page protocol -------------------------------------------------------------------------

  def test_a_page_request_is_evaluated_by_value_and_its_json_decoded
    fake = server(page_reply: JSON.generate({ "status" => "ok", "op" => "marker", "marker" => "m1" }))
    made = opened(fake)

    result = made.evaluate(scope, { "op" => "marker", "epoch" => "abc" })

    assert_equal "ok", result["status"]
    assert_equal "m1", result["marker"]
    evaluated = commands(fake, "Runtime.evaluate").last
    assert_equal true, evaluated.dig("params", "returnByValue")
    assert_equal true, evaluated.dig("params", "awaitPromise")
    assert_includes evaluated.dig("params", "expression"), '"op":"marker"'
    assert_includes evaluated.dig("params", "expression"), '"epoch":"abc"'
  end

  # A handed-over target carries the page it was handed at, and a document that moved on is a lost
  # scope — the same rule as a Safari tab the user navigated away from.
  def test_a_handed_over_target_that_shows_another_page_is_a_lost_scope
    server
    error = assert_raises(Wrangle::BridgeCallError) do
      bridge.evaluate({ "window_id" => "TARGET-A", "url" => "https://fixture.test/elsewhere" },
                      { "op" => "observe" })
    end

    assert_equal "scope_changed", error.code
    assert error.scope?
  end

  def test_a_vanished_target_is_a_lost_scope
    server
    error = assert_raises(Wrangle::BridgeCallError) { bridge.evaluate(scope("GONE"), { "op" => "observe" }) }

    assert_equal "window_gone", error.code
    assert error.scope?
  end

  def test_evaluating_without_a_scope_and_a_request_is_a_programming_error
    made = bridge

    assert_raises(ArgumentError) { made.evaluate(nil, { "op" => "observe" }) }
    assert_raises(ArgumentError) { made.evaluate(scope, "observe") }
  end

  def test_a_page_returning_something_that_is_not_json_is_reported_as_such
    fake = server(page_reply: "not json")
    error = assert_raises(Wrangle::BridgeError) { opened(fake).evaluate(scope, { "op" => "observe" }) }

    assert_match(/invalid JSON/, error.message)
  end

  def test_a_page_reply_with_no_status_is_not_a_result
    fake = server(page_reply: JSON.generate({ "value" => 1 }))
    error = assert_raises(Wrangle::BridgeError) { opened(fake).evaluate(scope, { "op" => "observe" }) }

    assert_match(/invalid result/, error.message)
  end

  def test_an_exception_in_the_page_names_the_exception
    fake = server(exception: "TypeError: document.body is null")
    error = assert_raises(Wrangle::BridgeCallError) { opened(fake).evaluate(scope, { "op" => "observe" }) }

    assert_equal "javascript_failed", error.code
    assert_match(/document.body is null/, error.message)
  end

  # --- a replaced document -----------------------------------------------------------------------

  # A navigation takes the installed runtime with it. Reinstalling and asking again is safe for a
  # read, and the observation that comes back is the fresh page.
  def test_a_read_whose_runtime_vanished_is_reinstalled_and_retried
    fake = server(runtime_missing: 1)

    assert_equal "ok", opened(fake).evaluate(scope, { "op" => "observe" })["status"]
    refute_empty evaluations(fake, "__wrangleSnapshot =")
  end

  # The rule the backend rests on: an act whose runtime vanished may have been delivered before the
  # document went. Re-sending it could click twice, so it is reported as a lost epoch.
  def test_an_act_whose_runtime_vanished_is_never_re_sent
    fake = server(runtime_missing: 1)
    made = opened(fake)
    before = evaluations(fake, '"op":"act"').length

    result = made.evaluate(scope, { "op" => "act", "node" => 7, "nonce" => "n1" })

    assert_equal "epoch_lost", result["status"]
    assert_equal before + 1, evaluations(fake, '"op":"act"').length
    refute_empty evaluations(fake, "__wrangleSnapshot ="), "the runtime was reinstalled"
  end

  def test_a_runtime_that_will_not_install_gives_up_rather_than_looping
    fake = server(runtime_missing: 99)
    error = assert_raises(Wrangle::BridgeError) { opened(fake).evaluate(scope, { "op" => "observe" }) }

    assert_match(/would not install/, error.message)
  end

  # --- the pipe ----------------------------------------------------------------------------------

  def test_client_frames_are_masked
    fake = server
    opened(fake).evaluate(scope, { "op" => "observe" })

    data = fake.frames.select { |frame| [0x0, 0x1, 0x2].include?(frame["opcode"]) }
    refute_empty data
    assert(data.all? { |frame| frame["masked"] }, "a client frame that is not masked is a protocol error")
  end

  def test_a_message_split_across_frames_is_reassembled
    fake = server(fragment: true, page_reply: JSON.generate({ "status" => "ok", "op" => "observe" }))

    assert_equal "ok", opened(fake).evaluate(scope, { "op" => "observe" })["status"]
  end

  # A ping is a question, and a client that ignores it gets disconnected by a real Chromium.
  def test_a_ping_is_answered_with_a_matching_pong
    fake = server(ping_before_reply: true)
    opened(fake).evaluate(scope, { "op" => "observe" })

    assert_includes fake.pongs, "keepalive"
  end

  def test_a_handshake_with_the_wrong_accept_key_is_refused
    server(bad_accept: true)
    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/wrong accept key/, error.message)
  end

  # A hang is the failure a session cannot recover from on its own, so it has to become an error the
  # caller can see rather than a command that never returns.
  def test_a_server_that_never_answers_times_out
    fake = server(silent: true)
    made = Wrangle::CdpBridge.new(endpoint: @socket, request_timeout: 0.3, startup_timeout: 0.3)
    @bridges << made

    assert_raises(Wrangle::BridgeTimeout) { made.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_empty fake.errors
  end

  # --- closing -----------------------------------------------------------------------------------

  # Only a target this bridge created may be closed: the same rule as a Safari window Wrangle did not
  # open.
  def test_closing_a_target_the_bridge_opened_closes_it
    fake = server
    made = opened(fake)

    assert_equal "TARGET-NEW-1", made.request("close", window_id: "TARGET-NEW-1", owned: true)["closed"]
    assert_includes http_paths(fake), "/json/close/TARGET-NEW-1"
  end

  def test_closing_a_target_the_bridge_only_attached_leaves_it_alone
    fake = server
    made = bridge
    made.request("attach", window_id: "TARGET-A")

    assert_equal({ "closed" => false }, made.request("close", window_id: "TARGET-A", owned: true))
    refute_includes http_paths(fake), "/json/close/TARGET-A"
  end

  def test_closing_without_owning_is_refused_by_name
    server
    error = assert_raises(Wrangle::BridgeCallError) { bridge.request("close", window_id: "TARGET-A", owned: false) }

    assert_equal "bad_request", error.code
  end

  def test_closing_a_target_twice_closes_nothing_the_second_time
    made = opened

    assert made.request("close", window_id: "TARGET-NEW-1", owned: true)["closed"]
    refute made.request("close", window_id: "TARGET-NEW-1", owned: true)["closed"],
           "the target is spent, so there is nothing left to close"
  end

  # --- what it does not do -----------------------------------------------------------------------

  # Placement is a property of a window, and a target has none. The message has to say which, because
  # the caller's next move is to drop the flag.
  def test_placement_operations_explain_themselves
    server
    made = bridge

    %w[displays bounds].each do |op|
      error = assert_raises(Wrangle::BridgeCallError) { made.request(op) }

      assert_equal "unsupported", error.code
      assert_match(/no window geometry/, error.message)
    end
  end

  def test_opening_with_a_display_is_refused_rather_than_quietly_ignored
    server
    error = assert_raises(Wrangle::BridgeCallError) do
      bridge.request("open", url: "https://fixture.test/", display: 1)
    end

    assert_equal "unsupported", error.code
    assert_match(/cannot honour --display/, error.message)
  end

  def test_opening_without_a_url_is_a_usage_error
    server
    assert_equal "usage", assert_raises(Wrangle::BridgeCallError) { bridge.request("open") }.code
  end

  def test_an_operation_with_no_rule_at_all_is_refused_by_name
    server
    error = assert_raises(Wrangle::BridgeCallError) { bridge.request("teleport") }

    assert_equal "unsupported", error.code
    assert_match(/does not support "teleport"/, error.message)
  end

  def test_a_request_starts_the_bridge_if_nobody_did
    server

    assert bridge.request("ping")["ok"]
  end

  # --- reading the endpoint ---------------------------------------------------------------------

  def test_a_relative_socket_path_is_resolved_against_the_working_directory
    assert_equal File.expand_path("tmp/chrome.sock"), Wrangle::Cdp::Endpoint.new("tmp/chrome.sock").to_s
  end

  # Chrome usually sends a length, but a body that arrives without one is still the body.
  def test_a_response_without_a_content_length_is_read_to_the_end
    fake = server(lengthless: true)

    listed = bridge.request("windows")["windows"]
    assert_equal(["TARGET-A"], listed.map { |w| w["window_id"] })
    assert_includes http_paths(fake), "/json/list"
  end

  def test_a_chunked_response_is_decoded
    server(chunked: true)

    listed = bridge.request("windows")["windows"]
    assert_equal(["TARGET-A"], listed.map { |w| w["window_id"] })
  end

  def test_a_response_with_no_status_line_is_reported
    server(statusless: true)
    error = assert_raises(Wrangle::BridgeError) { bridge.start }

    assert_match(/sent no HTTP status/, error.message)
  end

  def test_a_version_endpoint_that_refuses_is_reported_with_its_status
    server(version_status: 500)
    error = assert_raises(Wrangle::BridgeError) { bridge.start }

    assert_match(/HTTP 500 for the DevTools version/, error.message)
  end

  def test_an_unreadable_version_is_reported_as_unreadable
    server(version_body: "not json")
    error = assert_raises(Wrangle::BridgeError) { bridge.start }

    assert_match(/unreadable DevTools version/, error.message)
  end

  def test_a_refused_websocket_upgrade_is_reported_with_its_status
    server(refuse_upgrade: true)
    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/refused the upgrade \(HTTP 403\)/, error.message)
  end

  # A close frame is the endpoint saying the target went. It is read on the next call, acknowledged,
  # and reported, rather than pretending the connection is still there.
  def test_a_close_frame_from_the_endpoint_is_acknowledged_and_ends_the_connection
    fake = server(close_after_reply: true)
    made = bridge

    assert_equal "ok", made.evaluate(scope("TARGET-A"), { "op" => "observe" })["status"]
    error = assert_raises(Wrangle::BridgeError) { made.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_match(/WebSocket closed|closed the connection|connection failed/, error.message)
    20.times do
      break if acked_close?(fake)

      sleep 0.02
    end
    assert(acked_close?(fake), "a close frame has to be answered")
  end

  # Neither a keepalive pong nor a line that is not JSON is anybody's reply; both are stepped over.
  def test_a_pong_from_the_endpoint_is_stepped_over
    fake = server(pong_before_reply: true)

    assert_equal "ok", opened(fake).evaluate(scope, { "op" => "observe" })["status"]
  end

  def test_a_line_that_is_not_json_is_stepped_over
    fake = server(chatter: "not json at all")

    assert_equal "ok", opened(fake).evaluate(scope, { "op" => "observe" })["status"]
  end

  def test_a_cdp_error_is_reported_by_name
    server(cdp_error: "No target with given id found")
    error = assert_raises(Wrangle::BridgeCallError) { bridge.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_equal "cdp_error", error.code
    assert_match(/No target with given id found/, error.message)
  end

  def test_a_reply_with_no_result_is_not_a_page_result
    server(result_null: true)
    error = assert_raises(Wrangle::BridgeError) { bridge.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_match(/returned NilClass instead of a JSON string/, error.message)
  end

  def test_a_page_value_that_is_not_a_string_is_refused
    server(numeric_reply: 7)
    error = assert_raises(Wrangle::BridgeError) { bridge.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_match(/returned Integer instead of a JSON string/, error.message)
  end

  def test_a_page_result_larger_than_the_limit_is_refused
    server(huge: true)
    error = assert_raises(Wrangle::BridgeError) { bridge.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_match(/exceeded 4000000 characters/, error.message)
  end

  # --- attaching and closing, the rest of the table ---------------------------------------------

  def test_attaching_to_a_target_that_shows_another_page_is_a_lost_scope
    server
    error = assert_raises(Wrangle::BridgeCallError) do
      bridge.request("attach", window_id: "TARGET-A", url: "https://fixture.test/elsewhere")
    end

    assert_equal "scope_changed", error.code
  end

  def test_a_close_the_endpoint_refuses_reports_nothing_closed
    fake = server(close_status: 500)
    made = opened(fake)

    assert_equal({ "closed" => false }, made.request("close", window_id: "TARGET-NEW-1", owned: true))
  end

  # The target open created is already lost; a cleanup that fails too must not replace the failure
  # worth reporting.
  def test_a_failed_open_survives_a_cleanup_that_fails_too
    server(navigate_error: "net::ERR_FAILED", close_fails: true)
    error = assert_raises(Wrangle::BridgeCallError) do
      bridge.request("open", url: "https://fixture.test/", load_timeout: 2)
    end

    assert_equal "open_failed", error.code
  end

  def test_a_load_that_never_finishes_does_not_hold_open_hostage
    server(mute_ready: true)
    info = bridge.request("open", url: "https://fixture.test/new", load_timeout: 0.3)

    assert_equal "TARGET-NEW-1", info["window_id"]
    assert_equal "https://fixture.test/new", info["url"]
  end

  # --- a head or body that never ends ------------------------------------------------------------

  # The endpoint is not trusted to finish a sentence. A head that keeps streaming is dropped at the
  # cap rather than buffered for the whole deadline.
  def test_a_head_that_never_ends_is_given_up_on
    server(endless_head: true)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    error = assert_raises(Wrangle::BridgeError) { bridge.start }

    assert_match(/without/, error.message)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  # A chunk size is a number the endpoint chooses, so it is checked before it is allocated.
  def test_a_chunk_larger_than_a_body_is_refused_before_it_is_read
    server(huge_chunk: true)

    error = assert_raises(Wrangle::BridgeError) { bridge.start }

    assert_match(/announced a \d+-byte chunk/, error.message)
  end

  def test_chunks_that_add_up_past_a_body_are_refused
    server(endless_chunks: true)

    error = assert_raises(Wrangle::BridgeError) { bridge.start }

    assert_match(/larger than \d+ bytes/, error.message)
  end

  # --- a peer that stops reading or answering ----------------------------------------------------

  # A write to a peer that stopped reading fills the socket buffer and then waits, which is the same
  # shape of hang as a read. It ends at the deadline, not at the kernel's patience.
  def test_a_write_to_a_peer_that_stopped_reading_gives_up_at_the_deadline
    local, peer = UNIXSocket.pair
    local.setsockopt(Socket::SOL_SOCKET, Socket::SO_SNDBUF, 4096)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    assert_raises(Wrangle::BridgeTimeout) do
      Wrangle::Cdp.write_all(local, "x" * (4 * 1024 * 1024), Wrangle::Cdp.now + 0.3)
    end

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
  ensure
    local&.close
    peer&.close
  end

  # A deadline that has already passed means do not dial at all, which is what keeps a connect from
  # outliving the request that asked for it.
  def test_a_connect_has_a_deadline_of_its_own
    endpoint = Wrangle::Cdp::Endpoint.new("127.0.0.1:9")

    error = assert_raises(Wrangle::BridgeTimeout) { endpoint.open(0) }

    assert_match(/did not accept a connection in time/, error.message)
  end

  # A listener that never accepts is the local stand-in for an endpoint that stopped answering SYNs.
  # Whatever the kernel decides, the call is bounded.
  def test_a_listener_that_never_accepts_does_not_hold_a_connect_open_endedly
    listener = Socket.new(:INET, :STREAM)
    listener.bind(Addrinfo.tcp("127.0.0.1", 0))
    listener.listen(1)
    endpoint = Wrangle::Cdp::Endpoint.new("127.0.0.1:#{listener.local_address.ip_port}")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    begin
      endpoint.open(0.2)
    rescue Wrangle::BridgeError
      nil
    end

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
  ensure
    listener&.close
  end

  # A page that stops mid-frame leaves the connection half-read. Open swallows the timeout so the
  # target is still reported, so the connection has to be dropped there or the next call misparses.
  def test_a_timed_out_open_does_not_leave_its_connection_for_the_next_call
    fake = server(stall_mid_frame: true)
    made = bridge
    made.request("open", url: "https://fixture.test/new", load_timeout: 0.3)
    path = "/devtools/page/TARGET-NEW-1"
    assert_equal 1, handshakes_to(fake, path)

    assert_equal "ok", made.evaluate(scope, { "op" => "observe" })["status"]

    assert_equal 2, handshakes_to(fake, path),
                 "a connection left mid-frame must not be reused"
  end

  # --- what the endpoint is not allowed to send --------------------------------------------------

  # RFC 6455 forbids a server frame to be masked, so one that is means the stream is not a WebSocket
  # conversation any more.
  def test_a_masked_frame_from_the_endpoint_is_refused
    server(bad_frame: :masked)

    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/masked frame/, error.message)
  end

  def test_a_frame_with_reserved_bits_set_is_refused
    server(bad_frame: :rsv)

    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/reserved bits/, error.message)
  end

  def test_a_control_frame_over_125_bytes_is_refused
    server(bad_frame: :long_control)

    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/control frame over 125 bytes/, error.message)
  end

  def test_a_fragmented_control_frame_is_refused
    server(bad_frame: :fragmented_control)

    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/fragmented control frame/, error.message)
  end

  # A 101 that does not say it upgraded is not an upgrade, however good the accept key looks.
  def test_a_handshake_that_does_not_upgrade_the_connection_is_refused
    server(no_upgrade_header: true)

    error = assert_raises(Wrangle::BridgeError) { bridge.request("open", url: "https://fixture.test/") }

    assert_match(/without upgrading the connection/, error.message)
  end

  # Every request names the endpoint as localhost: the fake refuses to route one that does not, so a
  # request that forgot would fail here rather than at a real Chromium.
  def test_every_request_names_the_endpoint_as_localhost
    fake = server
    made = opened(fake)
    made.evaluate(scope, { "op" => "observe" })
    made.request("close", window_id: "TARGET-NEW-1", owned: true)

    assert_empty fake.errors
    hosts = fake.requests.map { |request| request["headers"]["host"] }
    assert_equal ["localhost"], hosts.uniq
    hands = fake.handshakes.map { |shake| shake["host"] }
    assert_equal ["localhost"], hands.uniq
  end

  # The scope check and the evaluate are two requests apart, and the target can go in between. That
  # is a lost scope, not a protocol failure.
  def test_a_target_that_vanishes_before_the_evaluate_is_a_lost_scope
    server(vanish_on_run: "TARGET-A")

    error = assert_raises(Wrangle::BridgeCallError) { bridge.evaluate(scope("TARGET-A"), { "op" => "observe" }) }

    assert_equal "window_gone", error.code
    assert error.scope?
  end
end
