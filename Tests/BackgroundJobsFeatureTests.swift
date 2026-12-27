// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum BackgroundJobsFeatureTests {
    static func run(_ suite: TestSuite) {
        projects(suite)
        launching(suite)
        containers(suite)
        typealias Support = BackgroundJobsSupport
        func job(_ values: [String: Any]) -> BackgroundJob? {
            let data = try! PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
            return Support.job(plist: data, path: "/tmp/example.plist")
        }

        // MARK: Reading a job file

        let server = job(["Label": "com.example.server",
                          "ProgramArguments": ["/usr/bin/python3", "-u", "/srv/app/server.py", "--lan"],
                          "StandardOutPath": "/tmp/out.log", "StandardErrorPath": "/tmp/err.log"])
        suite.expect(server?.label == "com.example.server" && server?.program == "server.py"
                     && server?.logPaths == ["/tmp/out.log", "/tmp/err.log"] && server?.state == .off,
                     "a job file gives its label, the script behind the interpreter and both logs")
        suite.expect(job(["Label": "a", "Program": "/opt/tool", "ProgramArguments": ["other"]])?.program == "tool",
                     "Program wins over the first argument, as in launchd")
        suite.expect(job(["Label": "a", "ProgramArguments": ["/bin/zsh", "-c", "echo hi"]])?.program == "zsh",
                     "an interpreter without a script file keeps its own name")
        suite.expect(job(["Label": "a", "StandardOutPath": "/tmp/a.log", "StandardErrorPath": "/tmp/a.log"])?
                        .logPaths == ["/tmp/a.log"]
                     && job(["Label": "a", "StandardOutPath": "/dev/null", "StandardErrorPath": "a.log"])?
                        .logPaths == [],
                     "a shared log counts once; the null device and relative paths are no log")
        suite.expect(job(["Program": "/opt/tool"]) == nil && Support.job(plist: Data("x{".utf8), path: "/x") == nil
                     && Support.job(plist: Data(), path: "/x") == nil,
                     "a file without a label, or that is no property list, is not a job")
        for label in ["", "gui/501", "two words", "line\nbreak"] {
            suite.expect(job(["Label": label]) == nil, "an unusable label is refused: \(label.debugDescription)")
        }

        // MARK: Reading launchd's list

        let listed = Support.parseList("PID\tStatus\tLabel\n880\t0\tcom.example.server\n-\t0\tcom.example.timer\n"
                                       + "-\t78\tcom.example.broken\n-\t-15\tcom.example.killed\nnoise\n")
        suite.expect(listed.count == 4, "the header and lines that are no job are skipped")
        suite.expect(Support.state(of: listed["com.example.server"]) == .running(pid: 880)
                     && Support.state(of: listed["com.example.timer"]) == .waiting
                     && Support.state(of: listed["com.example.broken"]) == .failed(status: 78)
                     && Support.state(of: listed["com.example.killed"]) == .failed(status: -15)
                     && Support.state(of: listed["com.example.absent"]) == .off,
                     "each line of the list becomes the state shown for the job")
        suite.expect(Support.state(of: .init(pid: 5, status: 1)) == .running(pid: 5),
                     "a job that runs again after a failure is running")

        var idle = BackgroundJob(label: "a", path: "/a", program: "", logPaths: [])
        idle.state = .waiting
        var busy = BackgroundJob(label: "b", path: "/b", program: "", logPaths: [])
        busy.state = .running(pid: 7)
        suite.expect([idle, busy].sorted(by: Support.comesBefore).map(\.label) == ["b", "a"],
                     "running jobs come before the others")

        suite.expect(Support.ports(of: 7, listening: [7: [4747], 9: [8766, 63107], 10: [3000]],
                                   parents: [(8, 7), (9, 8), (10, 1)]) == [4747, 8766]
                     && Support.ports(of: 7, listening: [10: [3000]], parents: []).isEmpty,
                     "a job has the lasting ports of its whole process family, and no others")

        // MARK: Actions

        guard var target = server else { return }
        suite.expect(Support.arguments(for: .start, job: target, uid: 501)
                        == ["bootstrap", "gui/501", "/tmp/example.plist"]
                     && Support.arguments(for: .runNow, job: target, uid: 501)
                        == ["kickstart", "gui/501/com.example.server"]
                     && Support.arguments(for: .stop, job: target, uid: 501)
                        == ["bootout", "gui/501/com.example.server"],
                     "actions stay in the user's own domain and name one job")
        let present = Support.Listed(pid: nil, status: 0)
        suite.expect(Support.reached(.stop, status: 36, listed: nil)
                     && !Support.reached(.stop, status: 0, listed: present)
                     && Support.reached(.start, status: 5, listed: present)
                     && !Support.reached(.start, status: 0, listed: nil)
                     && Support.reached(.runNow, status: 0, listed: present)
                     && !Support.reached(.runNow, status: 3, listed: present),
                     "start and stop trust launchd's list over the exit status")

        // MARK: Logs

        suite.expect(Support.logPath(for: target, exists: { _ in true }) == "/tmp/out.log"
                     && Support.logPath(for: target, exists: { $0 == "/tmp/err.log" }) == "/tmp/err.log"
                     && Support.logPath(for: target, exists: { _ in false }) == nil,
                     "the first log that exists opens")
        target.state = .failed(status: 1)
        suite.expect(Support.logPath(for: target, exists: { _ in true }) == "/tmp/err.log",
                     "a failed job opens its error log")

        // MARK: Texts and defaults

        for language in AppLanguage.allCases {
            let strings = FeatureStrings.backgroundJobs(language)
            let texts = Mirror(reflecting: strings).children.compactMap { $0.value as? String }
            suite.expect(texts.count == 26 && texts.allSatisfy { !$0.isEmpty },
                         "every background job text exists in \(language)")
            suite.expect(String(format: strings.stopFormat, "job").contains("job")
                         && String(format: strings.actionFailedFormat, "job").contains("job")
                         && String(format: strings.failedFormat, 78).contains("78")
                         && ["4", "9"].allSatisfy(String(format: strings.containersFormat, 4, 9).contains),
                         "background job formats take their values in \(language)")
            suite.expect(language == .enUS || strings.stopMessage != BackgroundJobsFeatureStrings.enUS.stopMessage,
                         "background job texts are translated in \(language)")
        }
        suite.expect(AppFeature.availabilityDefaults[AppFeature.backgroundJobs.availabilityKey] as? Bool == false
                     && AppFeature.backgroundJobs.permissions.isEmpty,
                     "Background Jobs starts uninstalled and needs no permission")
        suite.expect(SettingsBackupSupport.machineStateKeys.contains(DefaultsKey.backgroundJobsPinnedProjects)
                     && !SettingsBackupSupport.exportKeys().contains(DefaultsKey.backgroundJobsPinnedProjects),
                     "pinned commands, which can hold private values, never travel in a backup")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.panelUtilityBackgroundJobs] as? Bool == true,
                     "the panel tile is a registered preference, so it travels in backups")
    }

    // MARK: Projects started by hand

    private static func projects(_ suite: TestSuite) {
        typealias Support = LocalProjectsSupport
        let home = "/Users/me", site = "/Users/me/code/site"
        func process(_ pid: Int32, _ parent: Int32, _ arguments: [String], folder: String = "/Users/me/code/site",
                     executable: String? = nil, environment: [String: String] = [:]) -> LocalProcess {
            LocalProcess(pid: pid, parent: parent, folder: folder, executable: executable ?? "/bin/\(arguments[0])",
                         arguments: arguments, environment: environment)
        }
        func find(_ list: [LocalProcess], _ ports: [Int32: Set<Int>], jobs: Set<Int32> = []) -> [Support.Running] {
            Support.running(listening: ports, jobs: jobs, home: home) { pid in list.first { $0.pid == pid } }
        }
        let terminal = process(10, 1, ["Terminal"], folder: "/",
                               executable: "/System/Applications/Terminal.app/Contents/MacOS/Terminal")
        let prompt = process(11, 10, ["-zsh"], executable: "/bin/zsh")

        let two = find([terminal, prompt,
                        process(20, 11, ["pnpm", "dev"], environment: ["PATH": "/tools"]),
                        process(21, 20, ["sh", "-c", "vite"]), process(22, 21, ["node", "vite.js"]),
                        process(30, 11, ["pnpm", "wifi"]), process(31, 30, ["node", "wifi.mjs"])],
                       [22: [8787, 55453, 9229], 31: [8080]])
        suite.expect(two.count == 1 && two.first?.roots == [20, 30] && two.first?.project.ports == [8080, 8787]
                     && two.first?.project.commands.map(\.arguments) == [["pnpm", "dev"], ["pnpm", "wifi"]]
                     && two.first?.project.commands.first?.searchPath == "/tools",
                     "one folder is one project, with each command that was typed and its lasting ports")
        suite.expect(find([terminal, prompt, process(20, 11, ["bash", "-e", "./dev.sh"]), process(21, 20, ["node", "a.js"])],
                          [21: [3000]]).first?.project.commands.first?.arguments == ["bash", "-e", "./dev.sh"],
                     "a script is a command; the prompt it was typed at is not")
        suite.expect(find([process(20, 1, ["pnpm", "dev"]), process(21, 20, ["node", "a.js"], folder: site + "/web")],
                          [21: [3000]]).first?.project.folder == site,
                     "a server in a subfolder belongs to the command above it")
        suite.expect(find([process(20, 1, ["python3", "a.py"], folder: "/"), process(21, 20, ["node", "a.js"])],
                          [21: [3000]], jobs: [20]).isEmpty,
                     "what a launchd job started stays with the job")
        let agent = process(12, 10, ["claude"], executable: "/Users/me/x/claude.app/Contents/MacOS/claude")
        suite.expect(find([agent], [12: [5000]]).isEmpty
                     && find([agent, process(13, 12, ["zsh", "-c", "npm start"]), process(14, 13, ["npm", "start"])],
                             [14: [3000]], jobs: [12]).first?.roots == [14],
                     "an app is no project, and does not hide what was started from it")
        let python = "/opt/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python"
        let script = find([process(40, 1, [python, "server.py"], executable: python,
                                   environment: [Support.launcherVariable: "/Users/me/code/site/.venv/bin/python"])],
                          [40: [4748]])
        suite.expect(script.first?.project.commands.first?.arguments == [site + "/.venv/bin/python", "server.py"],
                     "Python is a program, kept by the interpreter that was asked for")
        let apple = "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9"
            + "/Resources/Python.app/Contents/MacOS/Python"
        suite.expect(find([process(41, 1, [apple, "a.py"], executable: apple)], [41: [8000]]).first?.roots == [41],
                     "the Python inside Xcode is a program too")
        suite.expect(Support.command(of: process(1, 1, ["npm run dev", "", ""], executable: "/bin/node")).arguments
                        == ["npm", "run", "dev"]
                     && Support.command(of: process(1, 1, ["serve", "a b", ""])).arguments == ["serve", "a b", ""],
                     "a command written over the first argument is taken apart, a real one is kept")
        suite.expect(find([process(50, 1, ["adb"])], [50: [5037]]).isEmpty && find([], [60: [80]]).isEmpty,
                     "helpers and processes that are gone are skipped")
        for (folder, expected) in [(site, true), (home, false), ("/", false), (home + "/Library/Containers/x", false),
                                   (home + "/.gradle/daemon", false), (site + "/.claude/worktrees/a", true),
                                   ("/Users/men/code", false), ("/opt/homebrew/var", false), ("/Volumes/Work/a", true)] {
            suite.expect(Support.isProject(folder: folder, home: home) == expected, "project folder: \(folder)")
        }
        suite.expect(Support.stablePorts([60000, 50001]) == [50001, 60000], "temporary ports show when there are no others")

        func project(_ folder: String, _ port: Int) -> LocalProject {
            LocalProject(folder: folder, commands: [], ports: [port])
        }
        let rows = Support.rows(running: [project("/w/b", 2), project("/x/api", 3)],
                                pinned: [project("/w/b", 1), project("/w/a", 4), project("/y/api", 5)])
        suite.expect(rows.map(\.name) == ["b", "x/api", "a", "y/api"] && rows.map(\.isRunning) == [true, true, false, false]
                     && rows.map(\.isPinned) == [true, false, true, true] && rows[0].project.ports == [2],
                     "running projects come first, pinned ones stay, and equal names show their folder")
        let saved = two.first?.project
        suite.expect((try? JSONDecoder().decode(LocalProject.self, from: JSONEncoder().encode(saved))) == saved,
                     "a pin reads back as it was saved")
    }

    private static func launching(_ suite: TestSuite) {
        typealias Support = LocalProjectsSupport
        func answer(_ count: Int32, _ strings: [String]) -> [UInt8] {
            withUnsafeBytes(of: count) { Array($0) } + Array("/bin/node\0\0\0\0".utf8)
                + strings.flatMap { Array($0.utf8) + [0] }
        }
        let parsed = Support.parseArguments(answer(3, ["node", "", "a=b", "PATH=/x:/y", "SECRET=1", "", "PATH=/no"]))
        suite.expect(parsed?.arguments == ["node", "", "a=b"] && parsed?.environment == ["PATH": "/x:/y"],
                     "arguments are read by count, and only known variables are kept")
        suite.expect(Support.parseArguments([]) == nil && Support.parseArguments(answer(9, ["node"])) == nil
                     && Support.parseArguments(answer(-1, ["node"])) == nil,
                     "a damaged answer is refused")

        // The real launch: hostile values must arrive untouched.
        let folder = NSTemporaryDirectory() + "vorssaint jobs $(x) '\(UUID().uuidString)"
        let files = FileManager.default
        try! files.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(atPath: folder) }
        let log = folder + "/out put.log"
        let command = LocalProjectCommand(folder: folder, arguments: ["/usr/bin/printf", "%s|", "$HOME", "a b", "';id;'", ""],
                                          searchPath: "/usr/bin:/bin")
        let result = BoundedProcessRunner.runInNewSession("/bin/zsh", Support.launchArguments(for: command, log: log),
                                                          timeout: 20, maxOutputBytes: 4096)
        suite.expect((Support.launchedPid(in: String(decoding: result.output, as: UTF8.self)) ?? 0) > 1,
                     "a launch answers with the process it started")
        var written = ""
        for _ in 0..<100 where written.isEmpty {
            Thread.sleep(forTimeInterval: 0.05)
            written = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        }
        suite.expect(written == "$HOME|a b|';id;'||", "a command runs in its folder with its arguments unread by the shell")
        suite.expect(Support.launchedPid(in: "hello\n") == nil
                     && Support.logName(for: "/a/x") != Support.logName(for: "/b/x")
                     && Support.logName(for: "/a/x").hasPrefix("x-"),
                     "each folder has a log of its own")
    }

    // MARK: Docker

    private static func containers(_ suite: TestSuite) {
        typealias Support = ContainerStacksSupport
        let id = String(repeating: "a", count: 63)
        let stacks = Support.parse("""
        \(id)1\trunning\tshop-web\tshop\t0.0.0.0:8080->80/tcp, [::]:8080->80/tcp
        \(id)2\texited\tshop-setup\tshop\t
        \(id)3\texited\tblog-web\tblog\t
        \(id)4\texited\tleftover\t\t
        \(id)5\tpaused\tcache\t\t6379/tcp
        --all\trunning\tbad\tshop\t
        WARNING: noise
        """)
        suite.expect(stacks.map(\.name) == ["cache", "shop", "blog", "leftover"]
                     && stacks[1].containerIDs == [id + "1", id + "2"] && stacks[1].runningCount == 1
                     && stacks[1].pages == [.init(container: "shop-web", port: 8080)] && stacks[0].pages.isEmpty
                     && stacks[0].isRunning && !stacks[0].isCompose && !stacks[2].isRunning,
                     "containers group by Compose project, running ones first; only real ids are kept")
        suite.expect(Support.visible(stacks, seen: []).map(\.name) == ["cache", "shop", "blog"]
                     && Support.visible(stacks, seen: ["container/leftover"]).count == 4,
                     "a single container that ended shows only when it was seen running")
        for (text, expected) in [("0.0.0.0:3000-3002->3000-3002/tcp", [3000, 3001, 3002]), ("127.0.0.1:81->80/tcp", [81]),
                                 ("0.0.0.0:62422->5432/tcp, [::]:62422->5432/tcp", []), ("8000/tcp", []), ("", []),
                                 ("192.168.1.5:80->80/tcp", []), ("0.0.0.0:53->53/udp", []),
                                 ("0.0.0.0:9-1->9-1/tcp, 0.0.0.0:x->80/tcp, 0.0.0.0:99999->80/tcp", [])] {
            suite.expect(Support.ports(text) == expected, "published ports: \(text)")
        }
        suite.expect(Support.parse("").isEmpty, "no containers is an empty list")
    }
}
