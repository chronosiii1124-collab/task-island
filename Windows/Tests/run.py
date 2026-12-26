# Run under the .NET 10 SDK. Only synthetic local files are supplied.
import tempfile, sqlite3, json, subprocess, time, uuid, os
from pathlib import Path
from contextlib import closing
tests=Path(__file__).resolve().parent
subprocess.run(['dotnet','build',str(tests/'Checks.csproj'),'-c','Release','-p:NuGetAudit=false','-p:UseSharedCompilation=false'],check=True)
if os.name!='nt':os.environ['TMPDIR']=str((tests/'bin').resolve())
with tempfile.TemporaryDirectory(dir=tests/'bin',prefix='模拟 空间-') as tmp:
    home=Path(tmp).resolve()
    (home/'fixture.marker').touch()
    dsh=home/'dsh';dsh.mkdir()
    now=time.time()
    for parent in [home,home/'other']:
        rows=dict(sessionListMetadata={'val':dict(blank=False,lastPromptAt=int((now-10)*1000))},
                  turnBoundary={'val':dict(lastTurn=1,lastStepBoundary={'kind':'end'})})
        (dsh/f'session-{uuid.uuid4()}.json').write_text(json.dumps(dict(record=dict(identity={'cwd':str(parent)},rows=rows))))
    # The context manager commits the transaction but does not close the Windows file handle.
    with closing(sqlite3.connect(home/'sessions.db')) as conn, conn:
        conn.execute("create table conversation_summaries(workspace_uris,conversation_id,status,not_fully_idle,killed,step_count,last_user_input_step_index,last_user_input_time,last_modified_time,title,nesting_depth,parent_conversation_id)")
        for parent in [home,home/'other']:
            conn.execute("insert into conversation_summaries values(?,?, 'CASCADE_RUN_STATUS_IDLE',0,0,7,4,datetime('now','-10 seconds'),datetime('now'),'local test',0,'')",(json.dumps([parent.as_uri()]),str(uuid.uuid4())))
        for status,steps,idx,bg in [('IDLE',2,-1,0),('IDLE',1,-1,0),('IDLE',2,-1,1),('RUNNING',1,-1,0),('IDLE',3,-2,0)]:
            conn.execute("insert into conversation_summaries values(?,?,?,?,0,?,?,datetime('now','-8 seconds'),datetime('now'),'first',0,'')",
                         (json.dumps([home.as_uri()]),str(uuid.uuid4()),"CASCADE_RUN_STATUS_"+status,bg,steps,idx))
        conn.execute("insert into conversation_summaries values(?,?, 'CASCADE_RUN_STATUS_IDLE',0,0,2,-1,NULL,datetime('now'),'no input',0,'')",
                     (json.dumps([home.as_uri()]),str(uuid.uuid4())))
    with closing(sqlite3.connect(home/'app38.db')) as conn, conn:
        conn.execute("create table conversation_summaries(workspace_uris,conversation_id,status,not_fully_idle,killed,step_count,last_user_input_step_index,last_user_input_time,last_modified_time,title,nesting_depth,parent_conversation_id)")
        root='file:///e%3A/%E8%B5%84%E6%96%99%20%E4%BB%93/任务岛/'
        for i,(scope,phase) in enumerate([(root,'RUNNING'),(root+'子项目','IDLE'),(root+'子项目','FAILED'),(root+'子项目','WAITING_FOR_USER'),(root[:-1]+'2','RUNNING'),(root,'UNKNOWN'),(root,'IDLE')]):
            stamp=1770000000
            conn.execute("insert into conversation_summaries values(?,?,?,0,0,?, -1,?,?,?,0,'')",
                     (json.dumps([scope]),str(uuid.uuid4()),"CASCADE_RUN_STATUS_"+phase,1 if i==6 else 4,
                      str(stamp) if i==1 else stamp if i%2 else stamp*1000,
                      str((stamp+1)*1000) if i==2 else (stamp+1)*1000,'同名测试'))
    subprocess.run(['dotnet',str(tests/'bin/Release/net10.0/Checks.dll'),str(home)],check=True)
    for phase in ('begin','finish','verify'):
        subprocess.run(['dotnet',str(tests/'bin/Release/net10.0/Checks.dll'),str(home),phase],check=True)
