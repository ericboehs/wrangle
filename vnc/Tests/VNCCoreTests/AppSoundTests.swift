import Foundation
import Testing
@testable import VNCCore

@Suite struct AppSoundTests {
    /// Well-known apps, and the ones macOS comes with.
    static let installed = """
        1Password|Audio Hijack|BetterDisplay|Blender|Botsun|ChatGPT|Citrix Workspace|Claude|CleanShot X|Cursor|Discord|Docker|\
        Downie 4|Ghostty|Google Chrome|Hammerspoon|Home Assistant|Ice|IINA|iTerm|Itsycal|Keyboard Maestro|Loopback|\
        Mac Mouse Fix|MacWhisper|Microsoft PowerPoint|Microsoft Teams|Obsidian|Okta Verify|Plex|Postgres|\
        Raycast|Rex|Safari|SF Symbols|Shortcat|Signal|Slack|SoundSource|SwiftBar|Swish|TestFlight|Typora|UTM|Windows App|Xcode|\
        zoom.us|App Store|Automator|Books|Calculator|Calendar|Chess|Clock|Contacts|Dictionary|FaceTime|FindMy|Font Book|\
        Freeform|Games|Home|Image Capture|Image Playground|iPhone Mirroring|Journal|Mail|Maps|Messages|Mission Control|\
        Music|News|Notes|Passwords|Phone|Photo Booth|Photos|Podcasts|Preview|QuickTime Player|Reminders|Shortcuts|Siri|\
        Stickies|Stocks|System Settings|TextEdit|Time Machine|Tips|TV|VoiceMemos|Weather|Activity Monitor|\
        AirPort Utility|Console|Disk Utility|Grapher|Magnifier|Print Center|Screen Sharing|Screenshot|Script Editor|\
        System Information|Terminal
        """.split(separator: "|").map(String.init)
    /// Real apps that are not among them.
    static let absent = """
        Photoshop|Spotify|Firefox|Notion|Zoom|Figma|Linear|Arc|Warp|Things|Bear|Word|Excel|Outlook|Pages|Numbers|Keynote|Teams|\
        Kitty|Alacritty|WezTerm|Zed|Steam|Telegram|WhatsApp|Tower|Craft|Codex|VS Code|Visual Studio Code|Sublime Text|Atom|\
        MacVim|Emacs|Nova|BBEdit|Transmit|Cyberduck|FileZilla|Fork|GitHub Desktop|Sourcetree|GitKraken|Postman|Insomnia|\
        TablePlus|Sequel Ace|DBeaver|Postico|Lightroom|Illustrator|InDesign|Premiere Pro|After Effects|Audition|Acrobat|\
        Final Cut Pro|Logic Pro|GarageBand|iMovie|Motion|Compressor|Pixelmator|Affinity Photo|Sketch|Canva|Miro|OBS|VLC|\
        HandBrake|Audacity|Ableton Live|Reaper|Tidal|Deezer|Pandora|Netflix|YouTube|Twitch|Brave|Opera|Edge|\
        Microsoft Edge|Microsoft Word|Microsoft Excel|Chromium|Vivaldi|Orion|DuckDuckGo|Dia|Comet|Dropbox|Box|Google Drive|\
        OneDrive|Evernote|OneNote|Todoist|TickTick|OmniFocus|Fantastical|Spark|Airmail|Superhuman|Thunderbird|Webex|Skype|\
        Loom|ScreenFlow|Camtasia|Snagit|Bartender|Alfred|LaunchBar|Rectangle|Magnet|Moom|Amethyst|Karabiner|Hazel|Dash|\
        Kaleidoscope|Proxyman|Charles|Wireshark|VirtualBox|VMware Fusion|Parallels|Tart|OrbStack|Podman|IntelliJ|PyCharm|\
        RubyMine|WebStorm|GoLand|DataGrip|CLion|Rider|Android Studio|Eclipse|Unity|Godot|RStudio|MATLAB|Zotero|Papers|\
        Calibre|Kindle|Audible|Overcast|Castro|Plexamp|Sonos|Roon|Vox|Doppler|Reeder|NetNewsWire|Twitter|Threads|Facebook|\
        Messenger|Instagram|TikTok|Reddit|LinkedIn|Mastodon|Ivory|Line|WeChat|Viber|Element|Mattermost|Zulip|Bitwarden|\
        LastPass|Dashlane|Enpass|Authy|Tailscale|WireGuard|Little Snitch|CleanMyMac|DaisyDisk|Stats|Amphetamine|Lungo|Flux|\
        Grammarly|Ulysses|Scrivener|iA Writer|Logseq|Roam|Anki|Duolingo|Minecraft|Perplexity|Gemini|Copilot|Ollama|LM Studio|\
        Windsurf|Hyper|Tabby|Rio|Termius|Prompt|Screens|TeamViewer|AnyDesk|Transmission|Keka|Pastebot|Maccy|Shottr|Kap|\
        Descript|DaVinci Resolve|Cinema 4D|Maya|Houdini|SketchUp|AutoCAD|Rhino|KiCad|Arduino|Scratch|Procreate|Krita|GIMP|\
        Inkscape|Acorn|Darkroom|Photomator|Capture One|Swift Playgrounds|Simulator|Instruments|Harvest|Toggl|Timing|Asana|\
        Trello|Jira|Basecamp|Shortcut|Front|QuickBooks|Quicken|Tooth Fairy|iPhoto|iTunes|Session|Wire|Sheets|Docs|\
        Slides|Meet|Strava|Calm|Swinsian|Mimestream|Nimble|Texts|Beeper|TextMate|TextSoap|Notability|GoodNotes|Reflect|Heptabase|\
        Mosaic|MindNode|Muse|Day One|Journey|Clocker|Klack|Slab|Calendars|Soulver|Numi|PCalc|Pocket|Tot|Tyme|Tuple|Pop|\
        Sizzy|Polypane|Sip|Typinator|Typeface|TextExpander|TextSniper|Espanso|Ghost|Ghostery|Terminus|Disco|Cloudy|Bookends|\
        MAMP|XAMPP|Fotor|FotoMagico|Remind|GoodTask|Tasks|Raindrop|Postbox|PostgreSQL|Switch|Muzzle|Stash|Stacher|Stack|\
        Slack Beta|Blend|Bundler|Docusign|Dockey|Doctor|Carrot Weather|Contacts Plus|Cardhop|Mailspring|Mailmate|Mela|\
        Paprika|Pasta|Paste|Peek|Plex Media Server|Plexus|Safing|Seafile|Signum|Sigil|Simplenote|Notability|Noted|Notejoy|\
        Notepad|Nota|Bootcamp|Boston|Botpress|Butler|Button|Canary|Curio|Curse|Courier|Cursive|Tempo|Tempest|Texture|Textual|\
        Musixmatch|Mimic|Maps Me|Magnify|Imagine|Preview Pro|Pure Ref|Podman Desktop|Podcast Studio|Resilio|Rect|Rekordbox
        """.split(separator: "|").map(String.init)

    static let apps = installed.map { NamedApp(name: $0, path: "/Applications/\($0).app") }

    @Test(arguments: [("Botswana", "Botsun"), ("bots on", "Botsun"), ("bots in", "Botsun"), ("Bot sun", "Botsun"), ("Botson", "Botsun"), ("but soon", "Botsun"),
                      ("goes tea", "Ghostty"), ("ghost tea", "Ghostty"), ("rake cast", "Raycast"), ("Ray cost", "Raycast"),
                      ("text at it", "TextEdit"), ("wrecks", "Rex"), ("obsidion", "Obsidian"), ("hammer spoon", "Hammerspoon"),
                      ("sefari", "Safari")])
    func opensWhatWasMeant(_ heard: String, _ name: String) {
        #expect(AppNames.bySound(heard, in: Self.apps) == .clear(Self.apps.first { $0.name == name }!))
    }

    /// What Parakeet wrote for “Open …” and “Switch to …” in the bench of voice/, with four voices, where it was not the
    /// name: most come to the app meant, the others to none.
    @Test func whatTheRecognizerWroteOpensTheAppMeantOrNone() {
        let wrote = [
            "Botsun": ["bots in", "bots in", "bots in", "bots in", "Botson"],
            "Ghostty": ["ghosty", "Ghosty", "ghosty", "Ghosty", "Ghosty", "ghosty", "ghost tea", "Ghost Te"],
            "Typora": ["Taikora", "Tipora", "type aura", "type aura", "type aura", "type aura"],
            "Itsycal": ["itsical", "its own", "it circle", "Ipsucle", "its equal", "its equal", "its cockle"],
            "iTerm": ["it urn", "a term", "a term", "it in", "a term", "it M", "item"],
        ]
        var right = 0
        for (name, words) in wrote {
            for heard in words {
                guard case .clear(let app) = AppNames.bySound(heard, in: Self.apps) else { print("NONE \(heard) for \(name)"); continue }
                #expect(app.name == name, "\(heard)")
                right += 1
            }
        }
        print("BY SOUND \(right) of \(wrote.values.joined().count)")
        #expect(right >= 21)
    }

    /// Near enough to be named, not to be opened.
    @Test(arguments: [("Boston", "Botsun"), ("box son", "Botsun"), ("box in", "Botsun"), ("Watson", "Botsun"), ("Cloud", "Claude"), ("Box", "Books"),
                      ("flex", "Plex"), ("ex code", "Xcode"), ("Ghost", "Ghostty"), ("contact", "Contacts")])
    func saysWhatComesNear(_ heard: String, _ name: String) {
        guard case .near(let names) = AppNames.bySound(heard, in: Self.apps) else { Issue.record("\(heard) opens an app"); return }
        #expect(names.first == name)
    }

    @Test func neverOpensAnotherAppForOneThatIsNotThere() {
        for heard in Self.absent {
            // Each app that sounds like it alone too, so that no second one near by is what keeps it from opening.
            let near = SoundMatch.ranked(heard, among: Self.installed).filter { $0.score >= SoundMatch.clear }.map(\.name)
            for apps in [Self.apps] + near.map({ name in Self.apps.filter { $0.name == name } }) {
                if case .clear(let app) = AppNames.bySound(heard, in: apps) { Issue.record("\(heard) opens \(app.name)") }
            }
        }
    }

    @Test func twoOfNearlyTheSameSoundAreNotChosenBetween() {
        let two = [NamedApp(name: "Botsun", path: "/a"), NamedApp(name: "Botson", path: "/b")]
        guard case .near(let names) = AppNames.bySound("Botswana", in: two) else { Issue.record("one was chosen"); return }
        #expect(Set(names) == ["Botsun", "Botson"])
        // One name, two apps.
        let same = [NamedApp(name: "Botsun", path: "/a"), NamedApp(name: "Botsun", path: "/b")]
        #expect(AppNames.bySound("Botswana", in: same) == .near(["Botsun", "Botsun"]))
        // Two names, one app.
        guard case .clear = AppNames.bySound("Botswana", in: two, identity: { _ in "one" }) else { Issue.record("one app, not two"); return }
    }

    @Test func aRiskyWordOrAnotherNumberOpensNothing() {
        let apps = ["Downie 4", "Send Anywhere"].map { NamedApp(name: $0, path: $0) }
        for heard in ["Downy 5", "send any where", "delete"] {
            if case .clear(let app) = AppNames.bySound(heard, in: apps) { Issue.record("\(heard) opens \(app.name)") }
        }
    }

    @Test func whatIsSaidWhenNothingOpens() {
        #expect(AppNames.missing("Boston") == #"there is no app named "Boston""#)
        #expect(AppNames.missing("Boston", near: ["Botsun", "Gh\nostty"]) == #"there is no app named "Boston"; near it: "Botsun", "Gh ostty""#)
    }

    /// A typed name never goes by sound.
    @Test func typedNamesStayExact() throws {
        #expect(try AppNames.match("Botswana", in: Self.apps) == nil)
    }
}
