"""Companion's interactive Hermes host: stream events with an actual approval UI.

The CLI one-shot mode deliberately denies interactive actions. This host uses the
installed Hermes session owner and its normal approval callbacks instead. No core
Hermes modules are modified or monkey-patched.
"""
import sys
import os
sys.path.insert(0, os.environ['BLACK_TEAM_HERMES_SOURCE'])
# Session profiles isolate history and settings, not the installed dependency
# store. Resolve Hermes' own store before the profile overrides its home;
# otherwise newer Hermes creates another Python/tool environment for every chat.
from pathlib import Path
# Black Team owns this one-shot process. An installed Hermes must not run its
# CLI update-completion tail or start a gateway while loading dependencies.
source = Path(os.environ['BLACK_TEAM_HERMES_SOURCE'])
modern_hermes = (source / 'hermes_cli/gateway_agent.py').is_file()
if modern_hermes:
    os.environ['HERMES_DISABLE_LAZY_INSTALLS'] = '1'
profile_home = os.environ.pop('HERMES_HOME', None) or os.environ.get('BLACK_TEAM_HERMES_PROFILE')
if profile_home:
    # Hermes may exec a selected interpreter during bootstrap.
    os.environ['BLACK_TEAM_HERMES_PROFILE'] = profile_home
try:
    if not os.environ.get('HERMES_RUNTIME_DIR'):
        from pm.environments import store_root
        os.environ['HERMES_RUNTIME_DIR'] = str(store_root(Path(os.environ['BLACK_TEAM_HERMES_SOURCE'])))
    if modern_hermes:
        from pm.environments import committed_venv, venv_python
        # The old in-tree Python may have a different ABI from the committed
        # packages Hermes activates. Select that generation in the install home.
        environment = committed_venv(source)
        if environment is not None and Path(sys.prefix).resolve() != environment.resolve():
            interpreter = str(venv_python(environment))
            os.execv(interpreter, [interpreter, *sys.argv])
    # Dependency activation also resolves install generations from the home.
    # Bootstrap against the installed home, then restore the isolated session.
    import hermes_bootstrap
finally:
    if profile_home is not None:
        os.environ['HERMES_HOME'] = profile_home
# Bootstrap exports scratch paths; rederive them for the restored conversation.
if callable(getattr(hermes_bootstrap, 'export_scratch_tmp_env', None)):
    hermes_bootstrap.export_scratch_tmp_env()
import argparse
import os
import atexit
from pathlib import Path

parser=argparse.ArgumentParser()
parser.add_argument('--query-file',required=True)
parser.add_argument('--toolsets',required=True)
parser.add_argument('--reasoning',default='none')
parser.add_argument('--resume')
parser.add_argument('--in',dest='workspace',required=True)
parser.add_argument('--max-turns',type=int,default=48)
parser.add_argument('--run-budget',type=float,default=1800)
args=parser.parse_args()
os.chdir(args.workspace)
os.environ['TERMINAL_CWD']=args.workspace
os.environ['HERMES_INTERACTIVE']='1'
os.environ.pop('HERMES_SINGLE_QUERY_SESSION',None)

runtime_context=int(os.environ['BLACK_TEAM_CONTEXT'])

from cli import HermesCLI,_run_cleanup,_install_single_query_signal_handlers
from hermes_cli.stream_json import StreamJsonEmitter
from hermes_cli.plugins import get_plugin_manager
from hermes_cli.approval_transport import ApprovalRequest
from tools.terminal_tool import set_approval_callback
from tools.computer_use.tool import set_approval_callback as set_computer_approval
from agent.redact import redact_sensitive_text

uses_gateway_cli = hasattr(HermesCLI, '_ensure_gateway_session')
toolsets = args.toolsets.split(',')
if uses_gateway_cli:
    from hermes_state_ids import new_session_id
    session_id = args.resume or new_session_id()
    model = os.environ['BLACK_TEAM_MODEL']
else:
    cli = HermesCLI(toolsets=toolsets, reasoning=args.reasoning,
                    max_turns=args.max_turns, run_budget=args.run_budget, resume=args.resume,
                    checkpoints=True, verbose=False)
    cli.tool_progress_mode = 'off'
    atexit.register(_run_cleanup)
    _install_single_query_signal_handlers(cli)
    session_id = cli.session_id or ''
    model = cli.model

# The app's selected folder is explicit on every turn, including resume.
os.chdir(args.workspace)
os.environ['TERMINAL_CWD'] = args.workspace
emitter = StreamJsonEmitter(model=model, session_id=session_id)


def start_embedded_agent():
    # Current HermesCLI delegates to a gateway. Use the in-process agent so the
    # companion approval callbacks and tool events stay on this process's pipes.
    from hermes_constants import parse_reasoning_effort
    from hermes_state import SessionDB
    from run_agent import AIAgent

    session_db = SessionDB()
    atexit.register(session_db.close)
    history = (session_db.get_messages_as_conversation(session_id, include_ancestors=True, repair_alternation=True)
               if args.resume else None)
    embedded = AIAgent(
        model=model, provider='custom', api_mode='chat_completions',
        base_url=os.environ['BLACK_TEAM_BASE_URL'], api_key=os.environ['OPENAI_API_KEY'],
        enabled_toolsets=toolsets, max_iterations=args.max_turns, run_budget_seconds=args.run_budget,
        reasoning_config=parse_reasoning_effort(args.reasoning), tool_progress_mode='off',
        quiet_mode=True, checkpoints_enabled=True, platform='cli', session_id=session_id,
        session_db=session_db, cwd=args.workspace,
    )
    atexit.register(embedded.close)
    return embedded, history

def tool_sizes(tools):
    """Characters of each tool description sent to the model (Black Team shows these as the cost of a tool group)."""
    import json
    sizes={}
    for tool in tools or []:
        try:
            definition=tool.get('function',tool)
            sizes[str(definition['name'])]=len(json.dumps(definition))
        except Exception:
            continue
    return sizes

def approval(command,description,**kwargs):
    registered=get_plugin_manager().get_approval_transport('companion')
    if registered is None:return 'deny'
    request=ApprovalRequest.create(command=redact_sensitive_text(command,force=True),
       description=redact_sensitive_text(description,force=True),pattern_key='companion-action',
       pattern_keys=('companion-action',),session_key=agent.session_id or session_id,surface='companion',
       allow_session=False,allow_permanent=False,timeout_seconds=300)
    decision=registered.present(request)
    return decision.choice if decision.request_id==request.request_id and decision.request_digest==request.digest else 'deny'

try:
    if uses_gateway_cli:
        agent, history = start_embedded_agent()
    else:
        if not cli._claim_active_session('cli', stderr=True):
            raise RuntimeError('This Hermes session is already running.')
        if not cli._ensure_runtime_credentials() or not cli._init_agent():
            raise RuntimeError('Hermes could not initialize the configured local model.')
        agent, history = cli.agent, cli.conversation_history
    set_approval_callback(approval)
    set_computer_approval(approval)
    emitter.attach(agent)
    agent.status_callback = lambda phase, message: emitter._emit(
        {'type': 'camp_status', 'phase': str(phase), 'message': str(message)})
    emitter._emit({'type':'camp_status','phase':'ready','message':f'Hermes tools ready · {runtime_context:,} token context · local compaction enabled'})
    emitter._emit({'type':'black_team_tools','tools':tool_sizes(getattr(agent, 'tools', None))})
    result = agent.run_conversation(user_message=Path(args.query_file).read_text(encoding='utf-8'),
                                    conversation_history=history)
    code = 1 if result.get('failed') or result.get('partial') or result.get('completed') is False else 0
    sys.exit(emitter.emit_result(result, session_id=agent.session_id or session_id, exit_code=code))
except KeyboardInterrupt:
    sys.exit(emitter.emit_result({'failed':True,'error':'Agent stopped.'},session_id=session_id,exit_code=130))
except Exception as error:
    sys.exit(emitter.emit_result({'failed':True,'error':str(error)},session_id=session_id,exit_code=1))
