#!/bin/bash
set -euo pipefail
# Exercise the packaged Linux files under a disposable home, never the user's profile.
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" XDG_DATA_HOME="$tmp/.local/share" XDG_CONFIG_HOME="$tmp/.config"
installer=(preview/omux-linux-x64-*.run)
[[ "${#installer[@]}" = 1 ]]
sh "${installer[0]}" --install-only
cd "$HOME/.local/opt/omux/current/resources/app"
test -x "$HOME/.local/bin/omux"
test -s "$XDG_DATA_HOME/applications/omux.desktop"
../omux-node <<'JS'
const assert = require('node:assert/strict');
const {terminalSessions}=require('./dist/terminal.cjs');
const {freshWorkspace}=require('./dist/workspace.cjs');
const pane=freshWorkspace().tabs[0].tree;
assert.equal(pane.profile,'bash');
let output='';
const timeout=setTimeout(()=>{console.error(output);process.exit(1)},15000);
const sessions=terminalSessions({isDestroyed:()=>false,send(type,id,data){
  if(type==='terminal:output')output+=data;
  if(type==='terminal:exit'){
    assert.match(output,/OMUX-LINUX-42/);
    clearTimeout(timeout);
    console.log('Linux terminal passed');
  }
}});
sessions.start({...pane,cols:100,rows:30}).then(()=>{
  sessions.write(pane.id,"echo OMUX-LINUX-$((6*7)); exit\r");
});
JS
