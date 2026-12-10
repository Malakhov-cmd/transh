// Cross-engine regression: raw input validation, complete config output, UI state.
const fs=require('fs'),path=require('path'),os=require('os'),cp=require('child_process'),assert=require('assert');
const root=path.resolve(__dirname,'../..');
const js=fs.readFileSync(path.join(root,'calculator.html'),'utf8').split('<script>')[1].split('</script>')[0];
const api=new Function(js.split('/* ============================== UI')[0]+';return {parseProfile,compute,emitSharding,emitResilience,emitUndertow,emitJvm};')();
const prod=fs.readFileSync(path.join(root,'calc/profiles/prod.kv'),'utf8');
function edit(values){let s=prod;for(const [k,v] of Object.entries(values))s=s.replace(new RegExp('^'+k+'=.*$','m'),'')+'\n'+k+'='+v+'\n';return s;}
const cases=[['prod',prod,0],...([2,4,6,8,12,16,24,32,64].map(r=>['ram'+r,edit({RAM_GB:r}),0])),['decimal08',edit({N:'08'}),0],['cpu3',edit({CPU:3}),0],['highLoad',edit({A_peak:300}),3],['broken',fs.readFileSync(path.join(root,'calc/profiles/broken.kv'),'utf8'),3],...Object.entries({fraction:{N:'4.5'},exponent:{N:'6e0'},hex:{N:'0x6'},empty:{N:''},huge:{N:'99999999999999999999'},productOverflow:{N:2147483647,class_main_user:2147483647},fractionPool:{class_main_user:'1.5'},negativeTq:{class_main_tq:-1},unusedInvalidPool:{class_document_tq:'1.5'},unknown:{A_peek:100},internal:{OUTDIR:'/tmp/unwanted'},missingEnv:{shard_1_target_env:999},twoMain:{shard_1_isMain:true},noMain:{shard_3_isMain:false},badBool:{env_4_isMeta:'yes'},badClass:{env_4_class:'other'},emptyUrl:{env_4_url:''},zeroPool:{class_main_user:0},idleOverPool:{MIN_IDLE:100},shortConnection:{CONN_TIMEOUT_MS:1},zeroSkew:{LB_SKEW:0},badSys:{L_sys:'50O0'}}).map(([n,v])=>[n,edit(v),2]),['duplicate',prod+'\nN=6',2],['noEquals',prod+'\nrandom',2]];
cases.push(['singleMeta',fs.readFileSync(path.join(root,'scenarios/single-meta-4cpu-8gb/input.kv'),'utf8'),0]);
cases.push(['threeMeta12GB',fs.readFileSync(path.join(root,'scenarios/three-meta-4cpu-12gb/input.kv'),'utf8'),0]);
const singleBase=fs.readFileSync(path.join(root,'scenarios/single-meta-4cpu-8gb/input.kv'),'utf8');
function loadProfile(values){let s=singleBase;for(const [k,v] of Object.entries({CPU:8,RAM_GB:24,L_user:500,L_sys:50,P_pg:500,...values}))s=s.replace(new RegExp('^'+k+'=.*$','m'),'')+'\n'+k+'='+v+'\n';return s;}
const loadCases=[
 ['load150one',{N:1,A_peak:150},0,225,255,301],
 ['load300two',{N:2,A_peak:300},0,225,255,301],
 ['load301two',{N:2,A_peak:301},0,226,256,302],
 ['load20one',{N:1,A_peak:20},0,90,120,256],
 ['floor60',{N:1,A_peak:60},0,90,120,256],
 ['aboveFloor61',{N:1,A_peak:61},0,92,122,256],
 ['roleTooSmall',{N:1,A_peak:150,L_user:200},3,225,255,301],
 ['budgetTooSmall',{N:2,A_peak:300,P_pg:400},3,225,255,301],
 ['overrideTooSmall',{N:1,A_peak:150,class_main_user:90},3,90,120,256],
 ['overrideEnough',{N:1,A_peak:150,class_main_user:250},0,250,280,326],
 ['legacySkewIgnored',{N:1,A_peak:150,LB_SKEW:10},0,225,255,301]
];
for(const [name,values,rc] of loadCases) cases.push([name,loadProfile(values),rc]);
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'dw-parity-'));
function norm(s){return s.split('\n').filter(x=>!x.startsWith('#')).join('\n').replaceAll("'ENC(<заполните>)'",'"ENC(<заполните>)"').trim();}
try{
 for(const [name,text,expected] of cases){
  const dir=path.join(temp,name);fs.mkdirSync(dir);const f=path.join(dir,'input.kv');fs.writeFileSync(f,text);
  const sh=cp.spawnSync('/bin/bash',[path.join(root,'calc/dw_calc.sh'),'--profile',f,'--outdir',dir],{encoding:'utf8'});
  assert.equal(sh.status,expected,name+': bash '+sh.stderr);
  let p,m,error;try{p=api.parseProfile(text);m=api.compute({...p.vars,keyList:p.keyList});}catch(e){error=e;}
  const rc=error?2:m.checks.some(c=>c.sev==='fail')?3:0;assert.equal(rc,expected,name+': JS '+error);
  if(!error){
   const expectedLoad=loadCases.find(c=>c[0]===name);
   if(expectedLoad) assert.deepEqual([m.envs[0].user,m.bulkhead,m.worker],expectedLoad.slice(3),name+': sizing');
   const addedPresets={6:['3840m','512m','512m'],12:['7680m','512m','1g'],24:['15g','512m','1g']};
   if(addedPresets[m.RAM_GB]) assert.deepEqual(m.jvm,addedPresets[m.RAM_GB],name+': JVM policy');
   for(const [file,emit] of [['sharding-properties.generated.yml','emitSharding'],['resilience4j.generated.yml','emitResilience'],['undertow.generated.yml','emitUndertow'],['jvm-launch.generated.sh','emitJvm']])assert.equal(norm(api[emit](m,'input',p.vars,p.keyList)),norm(fs.readFileSync(path.join(dir,file),'utf8')),name+': '+file);
   const report=fs.readFileSync(path.join(dir,'report.generated.md'),'utf8');for(const b of m.instanceBlocks)assert(report.includes('| '+b.statEst+' |'),name+': statistics');
  }
 }
 const elements=new Map(),downloads=[];
 function element(id){if(!elements.has(id))elements.set(id,{value:'',textContent:'',innerHTML:'',hidden:false,disabled:false,events:{},addEventListener(n,f){this.events[n]=f},appendChild(){},classList:{toggle(){}}});return elements.get(id);}
 const document={getElementById:element,querySelectorAll:()=>[],createElement:()=>({click(){downloads.push(this.download)}})};
 const url={createObjectURL:()=> 'blob:test',revokeObjectURL(){}};
 const ui=new Function('document','URL','Blob','setTimeout',js+';return {doCalc,last:()=>LAST};')(document,url,Blob,()=>{});
 element('btnDlAll').onclick();assert.equal(downloads.length,5);assert(downloads.every(n=>n.startsWith('prod_')));
 element('profile').value='N=oops';ui.doCalc();assert.equal(ui.last(),null);assert.equal(element('pane-sharding').textContent,'');assert(element('btnDlAll').disabled);
 element('btnDlAll').onclick();element('btnDlSharding').onclick();assert.equal(downloads.length,5);
 element('profile').value=prod;ui.doCalc();element('profile').events.input();assert.equal(ui.last(),null);assert(element('btnDlSharding').disabled);
 console.log('PARITY PASS: '+cases.length+' profiles; 4 generated configs compared; stale UI and 5 downloads checked');
}finally{fs.rmSync(temp,{recursive:true,force:true});}
