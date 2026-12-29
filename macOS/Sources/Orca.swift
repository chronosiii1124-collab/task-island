// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SQLite3
import Security

enum OrcaIndex {
    // Validate before clipping, splitting, trimming line breaks or converting a C string.
    // Reading with SQLite's byte count preserves embedded NULs. No rejected text is retained.
    enum Name:Equatable {
        case missing, placeholder, rejected, accepted(String)
        var value:String? {if case .accepted(let text)=self {return text};return nil}
        static func read(_ stmt:OpaquePointer,_ column:Int32,project:Bool=false)->Name {
            let type=sqlite3_column_type(stmt,column)
            if type==SQLITE_NULL {return .missing}
            guard type==SQLITE_TEXT,let bytes=sqlite3_column_text(stmt,column) else {return .rejected}
            let n=Int(sqlite3_column_bytes(stmt,column))
            guard n<=480,let raw=String(bytes:UnsafeBufferPointer(start:bytes,count:n),encoding:.utf8) else {return .rejected}
            if raw.allSatisfy({$0==" "}) {return .missing}
            guard let safe=Job.islandName(raw,explicitProject:true) else {return .rejected}
            // Neutral/numbered labels carry no name; a valid thread label can still replace them.
            if !project && Job.isOrcaPlaceholder(safe) {return .placeholder}
            return .accepted(safe)
        }
    }
    struct Session {
        let id:UUID
        let name:Name
        var title:String? {name.value}
        var project:String?
        var workspace:String?
        var location:String?
        var state:String?
        var outcome:String?
        var at:Double=0
    }

    // Query only local Codex handles in scope. After /clear the same tab may refer to
    // a different thread, so never follow historical handles or match by display name.
    static func lookup(_ threads:Set<UUID>,home:URL,gravity:Bool=false) throws -> [UUID:Session] {
        guard gravity || !threads.isEmpty else {return [:]}
        let file=home.appendingPathComponent("Library/Application Support/orca/agent-session-domain.db")
        guard threads.count<=900,file.resolvingSymlinksInPath().path==file.standardizedFileURL.path else {throw SourceError.unavailable}
        var db:OpaquePointer?
        defer {sqlite3_close(db)}
        guard sqlite3_open_v2(file.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK else {throw SourceError.unavailable}
        sqlite3_busy_timeout(db,100)
        let slots=Array(repeating:"?",count:threads.count).joined(separator:",")
        let sql=gravity ? """
        SELECT session_id,json_extract(record_json,'$.providerHandleChain[#-1].handle.nativeId'),
               json_extract(record_json,'$.conversationName'),json_extract(record_json,'$.location.workspaceId'),
               json_extract(record_json,'$.lastTurn.state'),json_extract(record_json,'$.lastTurn.outcome'),
               json_extract(record_json,'$.lastTurn.at')
        FROM agent_session_records
        WHERE json_valid(record_json) AND json_extract(record_json,'$.provider')='antigravity'
          AND json_extract(record_json,'$.location.executionHostId')='local'
          AND json_extract(record_json,'$.providerHandleChain[#-1].handle.agent')='antigravity'
          AND (json_extract(record_json,'$.lastTurn.state')='open' OR json_extract(record_json,'$.updatedAt')>=?)
        """ : """
        SELECT session_id,json_extract(record_json,'$.providerHandleChain[#-1].handle.threadId'),
               json_extract(record_json,'$.conversationName'),json_extract(record_json,'$.location.workspaceId')
        FROM agent_session_records
        WHERE json_valid(record_json)
          AND json_extract(record_json,'$.provider')='codex'
          AND json_extract(record_json,'$.location.executionHostId')='local'
          AND json_extract(record_json,'$.providerHandleChain[#-1].handle.provider')='codex'
          AND lower(json_extract(record_json,'$.providerHandleChain[#-1].handle.threadId')) IN (\(slots))
        """
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else {throw SourceError.unavailable}
        defer {sqlite3_finalize(stmt)}
        if gravity {sqlite3_bind_double(stmt,1,(Date().timeIntervalSince1970-86400)*1000)}
        for (i,thread) in threads.enumerated() {
            sqlite3_bind_text(stmt,Int32(i+1),thread.uuidString.lowercased(),-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
        }
        // Match the exact workspace, including its instance suffix. A folder may have several chats.
        let profile=home.appendingPathComponent("Library/Application Support/orca/profiles/local-default/profile-state.db")
        var meta:OpaquePointer?, query:OpaquePointer?
        defer {sqlite3_finalize(query);sqlite3_close(meta)}
        if profile.resolvingSymlinksInPath().path==profile.standardizedFileURL.path,
           sqlite3_open_v2(profile.path,&meta,SQLITE_OPEN_READONLY,nil)==SQLITE_OK {
            let lookup="""
            SELECT json_extract(m.payload,'$.displayName'),
                (SELECT json_extract(r.value,'$.displayName')
                 FROM profile_state_documents d,json_each(d.payload) r
                 WHERE d.domain='repos' AND 'repo:'||json_extract(r.value,'$.id')=json_extract(m.payload,'$.projectId') LIMIT 1)
            FROM profile_state_document_parts m
            WHERE m.domain='worktreeMeta' AND m.part_key=json_array(?)
            """
            sqlite3_prepare_v2(meta,lookup,-1,&query,nil)
        }
        var result=[UUID:Session](),seen=Set<UUID>()
        while true {
            let rc=sqlite3_step(stmt)
            if rc==SQLITE_DONE {return result}
            guard rc==SQLITE_ROW else {throw SourceError.unavailable}
            func text(_ col:Int32)->String {sqlite3_column_text(stmt,col).map{String(cString:$0)} ?? ""}
            guard let thread=UUID(uuidString:text(1)),gravity || threads.contains(thread) else {continue}
            guard seen.insert(thread).inserted,let id=UUID(uuidString:text(0)) else {
                result.removeValue(forKey:thread)
                continue
            }
            var session=Session(id:id,name:Name.read(stmt,2))
            let workspace=text(3)
            if gravity {
                session.location=workspace
                session.state=text(4)
                session.outcome=text(5)
                session.at=sqlite3_column_double(stmt,6)/1000
            }
            if let query,!workspace.isEmpty {
                sqlite3_reset(query)
                sqlite3_bind_text(query,1,workspace,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
                if sqlite3_step(query)==SQLITE_ROW {
                    session.workspace=Name.read(query,0).value
                    session.project=Name.read(query,1,project:true).value
                }
            }
            result[thread]=session
        }
    }
}

enum OrcaNavigation {
    // Orca 1.4.316 ships its local runtime client with the CLI. No chat deep link is
    // registered. Use the client's own local profile and never pass a pairing code.
    private static let reveal = #"""
    const [root, id, provider] = process.argv.slice(1);
    const {RuntimeClient} = require(root + "/Resources/app.asar.unpacked/out/cli/runtime/client.js");
    const client = new RuntimeClient(process.env.HOME + "/Library/Application Support/orca", 2200, null, null);
    const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
    (async () => {
        const r = (await client.call("agentSession.reveal", {sessionId:id})).result;
        if (!r.ok || r.sessionId !== id || r.agent !== provider || !r.workspaceId) return 2;
        // reveal alone can change the runtime snapshot while the desktop stays on
        // another workspace. Select the host window and its exact tab explicitly.
        const folder = r.workspaceId.startsWith("folder:");
        const worktree = folder ? r.workspaceId : "id:" + r.workspaceId;
        if (!folder) {
            const w = (await client.call("worktree.activate", {worktree, navigation:"host"})).result;
            if (w.worktreeId !== r.workspaceId || !w.activated || w.hostWindow !== "requested") return 2;
        }
        const list = async () => (await client.call("session.tabs.list", {worktree})).result;
        const matches = t => t.tabs.filter(x => x.type === "agent-session" && x.sessionId === id);
        await sleep(180);
        const tabs = matches(await list());
        if (tabs.length !== 1 || !tabs[0].id) return 2;
        const tabId = tabs[0].id;
        await client.call("session.tabs.activate", {worktree, tabId, navigation:"host"});
        let confirmed = false;
        for (const delay of [160, 260, 380, 520, 700]) {
            await sleep(delay);
            const t = await list(), rows = matches(t);
            if (rows.length !== 1 || rows[0].id !== tabId) return 3;
            const selected = t.activeTabId === tabId && rows[0].isActive === true;
            if (selected && confirmed) return 0;
            if (!selected && confirmed) return 3;
            confirmed = selected;
        }
        return 3;
    })().then(status => process.exit(status), () => process.exit(2));
    """#

    private static func verified(_ url:URL)->Bool {
        var code:SecStaticCode?,requirement:SecRequirement?
        let flags=SecCSFlags()
        let rule=#"anchor apple generic and identifier "com.stablyai.orca" and certificate leaf[subject.OU] = "6CX3WHS9HZ""#
        guard SecStaticCodeCreateWithPath(url as CFURL,flags,&code)==errSecSuccess,let code,
              SecRequirementCreateWithString(rule as CFString,flags,&requirement)==errSecSuccess,let requirement else {return false}
        return SecStaticCodeCheckValidity(code,flags,requirement)==errSecSuccess
    }

    @MainActor static func open(thread:UUID,expected:UUID?) async -> JumpResult {
        let apps=NSRunningApplication.runningApplications(withBundleIdentifier:AIProgram.orca.rawValue)
        guard apps.count==1,let app=apps.first,let url=app.bundleURL else {return .failed}
        let home=FileManager.default.homeDirectoryForCurrentUser
        let match=await Task.detached(priority:.userInitiated) { () -> (UUID,String)? in
            guard verified(url) else {return nil}
            if let entry=try? OrcaIndex.lookup([thread],home:home)[thread],expected==nil || expected==entry.id {
                return (entry.id,"codex")
            }
            if let expected,let entry=try? OrcaIndex.lookup([],home:home,gravity:true)[thread],entry.id==expected {
                return (entry.id,"antigravity")
            }
            return nil
        }.value
        guard let (session,provider)=match,!Task.isCancelled,!app.isTerminated else {return .failed}
        let root=url.appendingPathComponent("Contents")
        let task=Process()
        task.executableURL=root.appendingPathComponent("Helpers/Orca Agents.app/Contents/MacOS/Orca Agents")
        task.arguments=["-e",reveal,root.path,session.uuidString.lowercased(),provider]
        task.environment=["HOME":home.path,"PATH":"/usr/bin:/bin"]
        task.currentDirectoryURL=root
        task.standardInput=FileHandle.nullDevice
        task.standardOutput=FileHandle.nullDevice
        task.standardError=FileHandle.nullDevice
        do {try task.run()} catch {return .failed}
        let deadline=ProcessInfo.processInfo.systemUptime+6
        while task.isRunning {
            guard !Task.isCancelled,ProcessInfo.processInfo.systemUptime<deadline else {
                task.terminate()
                return .failed
            }
            try? await Task.sleep(nanoseconds:30_000_000)
        }
        guard !Task.isCancelled,task.terminationReason == .exit else {return .failed}
        if task.terminationStatus==3 {return .requested}
        guard task.terminationStatus==0,ConversationNavigation.activate(app) else {return .failed}
        for _ in 0..<12 {
            if Task.isCancelled {return .requested}
            if app.isActive {return .located}
            try? await Task.sleep(nanoseconds:60_000_000)
        }
        return .requested
    }
}
