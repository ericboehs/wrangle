# frozen_string_literal: true

require "fileutils"
require "open3"
require "shellwords"
require "socket"

# The Omarchy (Linux, Hyprland) desktop VM on coop as a stepper-vnc guest: `--vm qemu:omarchy`.
#
# The agent sees and drives it only over VNC. The bench reaches the guest's Chromium over CDP to open
# the task page and read the score, and its shell over two ssh hops for the clipboard and recording.
# Nothing here may fall back to this Mac's Safari: the bench's own wrangle calls carry the CDP
# endpoint and a WRANGLE_HOME of their own, so a session name can never match a host session.
#
# Needs both tunnels on this Mac:
#   ssh -f -N -L 127.0.0.1:5912:127.0.0.1:5912 -L 127.0.0.1:9333:127.0.0.1:9222 coop
class OmarchyGuest
  NAME = "qemu:omarchy"
  VNC = "127.0.0.1:5912"
  CDP = "127.0.0.1:9333"
  HOME = File.expand_path("~/.wrangle/bench-omarchy")
  PASSWORD_FILE = File.expand_path("~/.wrangle/vnc/coop-omarchy.pass")
  GUEST_SSH = "ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR " \
              "-p 2223 agent@127.0.0.1"
  # The desktop session's environment, which an ssh login does not have.
  SESSION = "export XDG_RUNTIME_DIR=/run/user/1000; " \
            "export WAYLAND_DISPLAY=$(ls /run/user/1000 | grep -E '^wayland-[0-9]+$' | head -1); "

  def self.selected?(name = ENV.fetch("WRANGLE_VM", nil)) = name == NAME

  def initialize(host: ENV.fetch("WRANGLE_OMARCHY_HOST", "coop"))
    @host = host
  end

  def check_tunnels!
    [VNC, CDP].each do |endpoint|
      host, port = endpoint.split(":")
      Socket.tcp(host, port.to_i, connect_timeout: 3, &:close)
    rescue SystemCallError
      raise "nothing listens on #{endpoint}; open the tunnels: ssh -f -N -L #{VNC}:127.0.0.1:5912 " \
            "-L #{CDP}:127.0.0.1:9222 #{@host}"
    end
  end

  # ssh argv that runs a script in the guest's desktop session.
  def command(script)
    ["ssh", @host, "#{GUEST_SSH} #{(SESSION + script).shellescape}"]
  end

  # A fresh Chromium, so tabs and page state from an earlier run are gone.
  def restart_browser
    out, status = Open3.capture2e("ssh", @host, "~/vms/omarchy/bench-chromium.sh about:blank")
    raise "Chromium did not start in the guest: #{out.strip[-200..] || out}" unless status.success?

    # "Click to update the system" sits over the page, one stray click from upgrading the VM mid-run.
    Open3.capture2e(*command("export OMARCHY_PATH=/usr/share/omarchy; omarchy-shell notifications dismissAll"))
  end

  def wrangle_env = { "WRANGLE_HOME" => HOME, "WRANGLE_CDP" => CDP }

  # wl-copy stays behind to serve the selection; with its output closed, ssh does not wait for it.
  def clipboard_command = command("wl-copy >/dev/null 2>&1").shelljoin

  def vnc_env
    { "WRANGLE_VNC" => VNC, "WRANGLE_VNC_PASSWORD_FILE" => PASSWORD_FILE,
      "WRANGLE_VNC_USERNAME" => nil, # a username means a macOS guest (input delay, cmd+v)
      "WRANGLE_VNC_CLIPBOARD_CMD" => clipboard_command }
  end

  # gpu-screen-recorder does not support the VM's virtual GPU, so frames come from grim, about two a
  # second, stamped with the time they arrive. Removing the .on file ends the loop and the video.
  def start_recording(name)
    file = "/tmp/wrangle-rec-#{name}"
    loop_script = "while [ -e #{file}.on ]; do grim -c -t jpeg -q 80 -; sleep 0.4; done | " \
                  "ffmpeg -loglevel error -y -use_wallclock_as_timestamps 1 -f image2pipe -c:v mjpeg -i - " \
                  "-vf scale=1280:-2 -r 4 -c:v libx264 -preset veryfast -pix_fmt yuv420p #{file}.mp4"
    system(*command("touch #{file}.on; setsid -f sh -c #{loop_script.shellescape} >#{file}.log 2>&1 </dev/null"))
    { "name" => name, "guest" => file }
  end

  def stop_recording(recording, dir)
    file = recording.fetch("guest")
    system(*command("rm -f #{file}.on; for i in $(seq 1 50); do " \
                    "pgrep -f '[f]fmpeg.*#{file}.mp4' >/dev/null || break; sleep 0.2; done"))
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "#{recording.fetch("name")}.mp4")
    copied = system(*command("cat #{file}.mp4"), out: path)
    system(*command("rm -f #{file}.mp4 #{file}.log"))
    copied && File.size?(path) ? path : nil
  end

  # What the task's Mac wording means on this desktop.
  def prompt_notes
    <<~NOTES
      The task page is already open in Chromium on a remote Linux desktop (Omarchy: Hyprland, a tiling window
      manager). Shortcuts use ctrl, not cmd. A "session" or "side" in the task means this: do any lookup the
      task allows in a NEW Chromium window (key ctrl+n first, then ctrl+l in that new window), and close it
      with ctrl+w once you have the fact; the windows tile side by side by themselves. Never press ctrl+l,
      ctrl+w or ctrl+r while the game window is in front: that navigates, closes or reloads the game and loses
      all progress. There is no Clock app: to keep time, open a terminal with super+return and run date.
    NOTES
  end
end
