# frozen_string_literal: true

require "json"
require "open3"
require "shellwords"
require_relative "omarchy_guest"

# One LibreOffice document, alone on a workspace of the Omarchy guest, the same way every time: a new
# LibreOffice profile, a new copy of the file, and no notifications over it.
class OfficeDesk
  WORKSPACE = "3"
  DIR = "$HOME/osw"
  PROFILE = "/tmp/wrangle-lo-profile"
  PORT = 2002
  SSH = %w[ssh -o ClearAllForwardings=yes -o ControlMaster=auto -o ControlPath=/tmp/wrangle-osw-%C
           -o ControlPersist=300].freeze
  SESSION = <<~SH
    export XDG_RUNTIME_DIR=/run/user/$(id -u) OMARCHY_PATH=/usr/share/omarchy
    export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus DISPLAY=:0
    export WAYLAND_DISPLAY=$(ls $XDG_RUNTIME_DIR | grep -E '^wayland-[0-9]+$' | head -1)
    export HYPRLAND_INSTANCE_SIGNATURE=$(ls -t $XDG_RUNTIME_DIR/hypr | head -1)
  SH
  # Prompts a new profile would open over the document, and the one a save to .xlsx or .docx asks.
  SETTINGS = {
    "/org.openoffice.Office.Common/Save/Document" => { "WarnAlienFormat" => "false" },
    "/org.openoffice.Office.Common/Misc" => { "ShowTipOfTheDay" => "false", "FirstRun" => "false" },
    "/org.openoffice.Setup/Product" => { "ooSetupLastVersion" => "26.2", "LastTimeDonateShown" => "4102444800",
                                         "LastTimeGetInvolvedShown" => "4102444800" }
  }.freeze
  # Saved through LibreOffice's own API, so no keystroke depends on where the agent left the focus.
  SAVE = <<~PY.freeze
    import uno
    local = uno.getComponentContext()
    resolver = local.ServiceManager.createInstanceWithContext("com.sun.star.bridge.UnoUrlResolver", local)
    context = resolver.resolve("uno:socket,host=127.0.0.1,port=#{PORT};urp;StarOffice.ComponentContext")
    desktop = context.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", context)
    documents = desktop.Components.createEnumeration()
    while documents.hasMoreElements():
        document = documents.nextElement()
        if hasattr(document, "store") and document.hasLocation():
            document.store()
            print("saved")
  PY

  def initialize(host: ENV.fetch("WRANGLE_OMARCHY_HOST", "coop"))
    @host = host
  end

  # The ssh command `wrangle atspi` reaches this guest with.
  def atspi_ssh = [*SSH, @host, *Shellwords.split(OmarchyGuest::GUEST_SSH)].shelljoin

  # A command that streams the guest's screen to its output, for Film.
  def capture_command(script) = [*SSH, @host, "#{OmarchyGuest::GUEST_SSH} #{(SESSION + script).shellescape}"]

  # Opens `path` (a local file) in a fresh LibreOffice. `accessibility` sets the session's switch, so a run
  # does not depend on what the last one left.
  def open(path, accessibility:)
    name = File.basename(path)
    close
    guest("rm -rf #{DIR} #{PROFILE}; mkdir -p #{DIR} #{PROFILE}/user; cat > #{PROFILE}/user/registrymodifications.xcu",
          settings)
    guest("cat > #{DIR}/#{name.shellescape}", File.binread(path))
    guest(<<~SH)
      busctl --user set-property org.a11y.Bus /org/a11y/bus org.a11y.Status IsEnabled b #{accessibility}
      hyprctl dispatch 'hl.dsp.focus({ workspace = "#{WORKSPACE}" })'
      omarchy-shell notifications dismissAll
      cd #{DIR}
      setsid -f soffice -env:UserInstallation=file://#{PROFILE} \
        '--accept=socket,host=127.0.0.1,port=#{PORT};urp;' --norestore --nologo #{name.shellescape} \
        >/tmp/wrangle-lo.log 2>&1 </dev/null
    SH
    wait_for(name)
  end

  # Saves the open document; false when there was none to save.
  def saved? = guest("timeout 20 python3 -", SAVE).include?("saved")

  # Copies every file the run left into `dir`, byte for byte.
  def collect(dir)
    names = guest("ls #{DIR}").split("\n").reject { _1.start_with?(".~lock") }
    names.each { |name| File.binwrite(File.join(dir, name), guest("cat #{DIR}/#{name.shellescape}")) }
  end

  def close
    guest("pkill -u agent soffice; for i in $(seq 1 20); do pgrep -u agent soffice.bin >/dev/null || exit 0; " \
          "sleep 0.2; done; pkill -9 -u agent soffice.bin; true")
  end

  def leave
    close
    guest("rm -rf #{DIR} #{PROFILE}; hyprctl dispatch 'hl.dsp.focus({ workspace = \"1\" })'; " \
          "busctl --user set-property org.a11y.Bus /org/a11y/bus org.a11y.Status IsEnabled b false")
  end

  private

  def guest(script, data = "")
    out, status = Open3.capture2(*SSH, @host, "#{OmarchyGuest::GUEST_SSH} #{(SESSION + script).shellescape}",
                                 stdin_data: data, binmode: true, err: File::NULL)
    raise "cannot reach the Omarchy guest through #{@host}" if status.exitstatus == 255

    out
  end

  # A splash or a recovery window comes first; the document's own window has its name in the title.
  def wait_for(name)
    60.times do
      windows = JSON.parse(guest("hyprctl clients -j"))
      if windows.any? { _1["title"].include?(name) && _1["class"].start_with?("libreoffice") }
        sleep 1.5 # toolbars and the first layout arrive after the title
        return
      end
      sleep 0.4
    end
    raise "LibreOffice did not open #{name}"
  end

  def settings
    items = SETTINGS.flat_map do |path, values|
      values.map do |name, value|
        "<item oor:path=\"#{path}\"><prop oor:name=\"#{name}\" oor:op=\"fuse\"><value>#{value}</value></prop></item>"
      end
    end
    '<?xml version="1.0" encoding="UTF-8"?><oor:items xmlns:oor="http://openoffice.org/2001/registry" ' \
      "xmlns:xs=\"http://www.w3.org/2001/XMLSchema\">#{items.join}</oor:items>"
  end
end
