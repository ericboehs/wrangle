import Foundation
import Testing
@testable import VNCCore

@Suite struct DestinationTests {
    @Test func onlyLocalAndAlone() throws {
        let step = #"{"action":"address","text":"cats"}"#
        #expect(try LocalBatch.parse("[\(step)]") == [.address("cats", enter: false)])
        #expect(throws: VNCUsageError.self) { try LocalBatch.parse("[\(step)]", guarded: true) }
        #expect(throws: VNCUsageError.self) { try LocalBatch.parse("[\(step),\(step)]") }
        for bad in ["javaScript:foo", "file:///tmp/a", "data:a", "a\nb", "", "\t"] {
            let data = try JSONEncoder().encode([["action": "address", "text": bad]])
            #expect(throws: VNCUsageError.self) { try LocalBatch.parse(String(decoding: data, as: UTF8.self)) }
        }
    }

    @Test func spokenLookupScansOnceAndKeepsAliases() throws {
        let app = NamedApp(name: "Dex", path: "/Dex.app")
        let alias = NamedApp(name: "Hidden Box", path: app.path)
        var scans = 0
        func scan() -> [NamedApp] { scans += 1; return [app, alias] }
        let exact = try AppNames.lookup("Dex", exact: app.path, installed: scan())
        #expect(exact.path == app.path)
        #expect(scans == 0)
        let heard = try AppNames.lookup("decks", exact: nil, installed: scan())
        #expect(heard.path == nil)
        #expect(AppNames.bySound("decks", in: heard.apps) == .clear(app))
        #expect(heard.apps.contains(alias))
        #expect(scans == 1)
        #expect(try AppNames.lookup("Hidden-Box", exact: nil, installed: scan()).path == app.path)
        #expect(scans == 2)
    }

    @Test func sitesCompeteWithApps() {
        let site = NamedApp(name: "Hacker News", path: "https://news.ycombinator.com")
        #expect(AppNames.bySound("Hacky News", in: [site]) == .clear(site))
        let other = NamedApp(name: "Hacker Newz", path: "/other")
        if case .clear = AppNames.bySound("Hacky News", in: [site, other]) { Issue.record("ambiguous") }
    }

    @Test func excludedByAnyNameOrBundle() {
        let rules = Destinations(sites: [:], blocked: ["Secret Box", "org.example.lock"], families: ["org.hidden."])
        let alias = NamedApp(name: "Garden", path: "/Garden.app")
        #expect(rules.permits(alias, aliases: [], bundle: "org.example.garden"))
        #expect(!rules.permits(alias, aliases: [], bundle: "org.example.lock"))
        #expect(!rules.permits(alias, aliases: [], bundle: "org.hidden.garden"))
        #expect(!rules.permits(alias, aliases: [NamedApp(name: "Secret-Box", path: alias.path)], bundle: "org.example.garden"))
    }

    @Test func shortSounds() {
        let app = NamedApp(name: "Dex", path: "/Dex.app")
        #expect(AppNames.bySound("decks", in: [app]) == .clear(app))
        #expect(AppNames.bySound("dacks", in: [app], spokenOpen: true) == .clear(app))
        #expect(AppNames.bySound("dacks", in: [app]) == .near([app.name]))
        if case .clear = AppNames.bySound("docks", in: [app], spokenOpen: true) { Issue.record("distant vowel") }
        #expect(SoundMatch.choose("dacks", among: [app.name]) != .clear(app.name))
    }

    @Test func everydayWords() {
        let names = """
        Safari|Mail|Contacts|Calendar|Reminders|Notes|Maps|Messages|FaceTime|Photos|Music|Podcasts|TV|News|Books|\
        Chess|Clock|Stocks|Weather|Home|Preview|Shortcuts|Freeform|Calculator|Dictionary|Stickies|Font Book|TextEdit|Pages|Numbers|\
        Keynote|GarageBand|iMovie|Photo Booth|QuickTime Player|Find My|Voice Memos|Image Capture|Time Machine|Tips|Journal|Phone|Games|Magnifier|Finder|\
        AirPort Utility|ColorSync Utility|Grapher|Screenshot|Print Center|System Information|Mission Control|Automator|Console|Disk Utility|Activity Monitor|Terminal|Script Editor|Passwords|App Store|\
        Firefox|Google Chrome|Microsoft Edge|Brave|Opera|Chromium|Vivaldi|Orion|Arc|DuckDuckGo|Thunderbird|Outlook|Word|Excel|PowerPoint|\
        Discord|Signal|Telegram|WhatsApp|Slack|Teams|Zoom|Webex|Skype|Dropbox|OneDrive|Google Drive|Box|Evernote|Notion|\
        Things|Todoist|Bear|Spark|Airmail|Fantastical|Day One|Obsidian|Ulysses|Craft|Trello|Asana|Linear|Miro|Figma|\
        Sketch|Canva|Illustrator|Photoshop|Acrobat|Lightroom|Affinity Photo|Final Cut Pro|Logic Pro|Blender|Audacity|HandBrake|VLC|Spotify|Steam|\
        Kindle|Audible|Overcast|Sonos|Plex|Tidal|Netflix|Twitch|Facebook|Instagram|LinkedIn|Reddit|YouTube|Messenger|Mastodon|\
        Alfred|Raycast|Rectangle|Magnet|Hazel|Dash|Tower|Fork|Postman|Nova|Sublime Text|Transmit|FileZilla|Keka|Bitwarden
        """.split(separator: "|").map { NamedApp(name: String($0), path: String($0)) }
        let words = """
        settings inbox options preferences account profile logout login sign register cancel okay yes no continue back next previous done finish
        save open close edit view file format window help tools search find replace print copy paste cut undo redo select
        all none new recent favorites history bookmarks downloads uploads documents pictures videos desktop folder shared cloud drive trash bin empty
        add remove create delete send reply forward share post publish submit buy pay order checkout subscribe install update upgrade restart
        start stop pause resume play record rewind skip mute sound audio video camera microphone speaker screen display full zooming fit
        first second third last top bottom left right up down here there this that one two three four five more
        less show hide expand collapse menu button link icon toolbar sidebar tab page address bar reload refresh go return enter
        accept decline agree confirm allow deny connect disconnect enable disable lock unlock reset clear apply change manage details info about
        today tomorrow yesterday morning evening time date day week month year people person name number email chat message note photo
        song movie story article work school family friends house car food water coffee light dark red blue green small large
        """.split(whereSeparator: \.isWhitespace).map(String.init)
        #expect(Set(words).count == 200)
        #expect(names.count == 150)
        let all = names.map(\.name) + AppSoundTests.installed + AppSoundTests.absent + ["Dex", "Code"]
        let short = Set(all.filter { (3...4).contains($0.count) }).sorted().map { NamedApp(name: $0, path: $0) }
        for word in words {
            for app in short where AppNames.key(word) != AppNames.key(app.name) {
                if case .clear = AppNames.bySound(word, in: [app], spokenOpen: true) { Issue.record("\(word) → \(app.name) alone") }
            }
            if case .clear(let app) = AppNames.bySound(word, in: names, spokenOpen: true) { Issue.record("\(word) → \(app.name)") }
        }
    }
}
