const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const {join} = require('node:path');
const {commands,ghostty} = require('../src/project-actions.cjs');

test('project actions stay single-line, bounded and unique', async t => {
  const root = await fs.mkdtemp(join(require('node:os').tmpdir(),'omux-actions-'));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  const file = join(root,'omux.json');
  assert.deepEqual(await commands(root),[]);
  const action={name:'Tests',command:'npm test'};
  await fs.writeFile(file, JSON.stringify({commands:[action,{name:'tests',command:'duplicate'},
    {name:'Newline',command:'a\rb'}, {name:'Escape',command:'\x1b'}, {name:'RTL',command:'\u202e'},null]}));
  assert.deepEqual(await commands(root),[action]);
  await fs.writeFile(file, ' '.repeat(65537));
  assert.deepEqual(await commands(root),[]);
});
test('Ghostty imports appearance only',()=>{
  assert.deepEqual(ghostty('font-size = 15\nforeground = #ff0011\npalette = 2=#aabbcc\ncommand=ignore\nbackground=url(x)'),
    {fontSize:15,theme:{foreground:'#ff0011',green:'#aabbcc'}});
});

test('Git review separates staged and working tree changes', async t => {
  const dir=await fs.mkdtemp(join(require('node:os').tmpdir(),'omux-diff-'));
  t.after(()=>fs.rm(dir,{recursive:true,force:true}));
  const git=(...args)=>require('node:child_process').execFileSync('git',['-C',dir,...args]);
  git('init','-q');
  await fs.writeFile(join(dir,'example'),'first\n');
  git('add','example');
  await fs.writeFile(join(dir,'example'),'second\n');
  const {diff}=require('../src/project-actions.cjs');
  assert.match(await diff(dir,true),/^\+first$/m);
  assert.match(await diff(dir,false),/^\+second$/m);
});
