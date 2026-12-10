// Independent review probes. Original calculator files are not modified.
const fs=require('fs'), path=require('path'), cp=require('child_process');
const root=path.resolve(__dirname,'..');
const html=fs.readFileSync(path.join(root,'calculator.html'),'utf8');
const js=html.split('<script>')[1].split('</script>')[0];
const mod=new Function(js.split('/* ============================== UI')[0]+';return {parseProfile,compute,emitSharding};')();
const original=fs.readFileSync(path.join(root,'calc/profiles/prod.kv'),'utf8');
function profile(overrides){let s=original;for(const [k,v] of Object.entries(overrides)){s=s.replace(new RegExp('^'+k+'=.*$','m'),'');s+='\n'+k+'='+v+'\n';}return s;}
const cases={prod:{},dev_1cpu_2gb:{N:1,CPU:1,RAM_GB:2,A_peak:5},dev_2cpu_4gb:{N:1,CPU:2,RAM_GB:4,A_peak:5},large_16cpu_64gb:{CPU:16,RAM_GB:64},fleet_12:{N:12},high_load:{A_peak:300},zero_db_budget:{P_pg:0},zero_sys_limit:{L_sys:0},zero_skew:{LB_SKEW:0,A_peak:10000},different_db_same_server:{env_6_url:'jdbc:postgresql://meta-db.example.sbrf.ru:5432/documents'},different_options_same_db:{env_6_url:'jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator?ApplicationName=doc'},missing_env:{shard_1_target_env:999},two_main:{shard_1_isMain:true},no_main:{shard_3_isMain:false},zero_pool:{class_main_user:0},idle_above_max:{MIN_IDLE:100},short_connection_timeout:{CONN_TIMEOUT_MS:1},fractional_pool:{class_main_user:'1.5'},exponent_n:{N:'6e0'},leading_zero_n:{N:'08'},empty_n:{N:''},typo_key:{A_peek:9999}};
const results=[];
for(const [name,overrides] of Object.entries(cases)){
 const dir=path.join(__dirname,name);fs.mkdirSync(dir,{recursive:true});const text=profile(overrides),file=path.join(dir,'input.kv');fs.writeFileSync(file,text);
 const shell=cp.spawnSync('/bin/bash',[path.join(root,'calc/dw_calc.sh'),'--profile',file,'--outdir',dir],{encoding:'utf8'});
 fs.writeFileSync(path.join(dir,'stderr.txt'),shell.stderr);let browser;
 try{const p=mod.parseProfile(text),m=mod.compute({...p.vars,keyList:p.keyList});const yaml=mod.emitSharding(m,name,p.vars,p.keyList);browser={status:m.checks.some(c=>c.sev==='fail')?'FAIL':'ACCEPT',pools:m.envs.map(e=>e.user),bulkhead:m.bulkhead,worker:m.worker,jvm:m.jvm,instances:m.instanceBlocks,mainCount:(yaml.match(/isMain: true/g)||[]).length};}catch(e){browser={error:e.message};}
 results.push({name,bashRC:shell.status,bashError:shell.stderr.trim(),js:browser});
}
fs.writeFileSync(path.join(__dirname,'results.json'),JSON.stringify(results,null,2));
for(const r of results)console.log(r.name,'bash='+r.bashRC,'js='+(r.js.error||r.js.status),'pools='+r.js.pools,'worker='+r.js.worker,'main='+r.js.mainCount);
// Exercise real UI handlers using a minimal DOM, without replacing calculator logic.
const elements=new Map();function element(id){if(!elements.has(id))elements.set(id,{value:'',textContent:'',innerHTML:'',hidden:false,addEventListener(){},appendChild(){},classList:{toggle(){}}});return elements.get(id);}
const document={getElementById:element,querySelectorAll(){return []},createElement(){return {click(){}}},body:{appendChild(){}}};
try{
 const ui=new Function('document','URL','Blob','setTimeout',js+';return {doCalc,last:()=>LAST};')(document,URL,Blob,setTimeout);
 element('profile').value=original;ui.doCalc();const before=element('pane-sharding').textContent;
 element('profile').value='N=oops';ui.doCalc();
 const state={downloadAllHandler:typeof element('btnDlAll').onclick,staleYamlAfterError:element('pane-sharding').textContent===before,lastStillPresent:!!ui.last(),error:element('errBox').textContent};
 fs.writeFileSync(path.join(__dirname,'ui-results.json'),JSON.stringify(state,null,2));console.log('UI',state);
}catch(e){console.log('UI harness error:',e.message);}
