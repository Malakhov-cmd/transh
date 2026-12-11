// Cross-engine regression: raw input validation, complete config output, UI state.
const fs=require('fs'),path=require('path'),os=require('os'),cp=require('child_process'),assert=require('assert');
const root=path.resolve(__dirname,'../..');
const js=fs.readFileSync(path.join(root,'calculator.html'),'utf8').split('<script>')[1].split('</script>')[0];
const api=new Function(js.split('/* ============================== UI')[0]+';return {PRESET_PROD,parseProfile,compute,buildReportHtml,buildReportMarkdown,emitSharding,emitResilience,emitUndertow,emitJvm};')();
const prod=fs.readFileSync(path.join(root,'calc/profiles/prod.kv'),'utf8');
assert.deepStrictEqual(api.parseProfile(api.PRESET_PROD).vars,api.parseProfile(prod).vars,'ПРОМ: HTML and KV contain the same inputs');
function edit(values){let s=prod;for(const [k,v] of Object.entries(values))s=s.replace(new RegExp('^'+k+'=.*$','m'),'')+'\n'+k+'='+v+'\n';return s;}
const cases=[['prod',prod,0],...([2,4,6,8,12,16,24,32,64].map(r=>['ram'+r,edit({RAM_GB:r}),0])),['decimal08',edit({N:'08'}),0],['cpu3',edit({CPU:3}),0],['highLoad',edit({A_peak:300}),3],['broken',fs.readFileSync(path.join(root,'calc/profiles/broken.kv'),'utf8'),3],...Object.entries({fraction:{N:'4.5'},exponent:{N:'6e0'},hex:{N:'0x6'},empty:{N:''},huge:{N:'99999999999999999999'},productOverflow:{N:2147483647,class_main_user:2147483647},fractionPool:{class_main_user:'1.5'},negativeTq:{class_main_tq:-1},unusedInvalidPool:{class_document_tq:'1.5'},unknown:{A_peek:100},internal:{OUTDIR:'/tmp/unwanted'},missingEnv:{shard_1_target_env:999},twoMain:{shard_1_isMain:true},noMain:{shard_3_isMain:false},badBool:{env_4_isMeta:'yes'},badClass:{env_4_class:'other'},emptyUrl:{env_4_url:''},zeroPool:{class_main_user:0},idleOverPool:{MIN_IDLE:100},shortConnection:{CONN_TIMEOUT_MS:1},zeroSkew:{LB_SKEW:0},badSys:{L_sys:'50O0'}}).map(([n,v])=>[n,edit(v),2]),['duplicate',prod+'\nN=6',2],['noEquals',prod+'\nrandom',2]];
cases.push(['singleMeta',fs.readFileSync(path.join(root,'scenarios/single-meta-4cpu-8gb/input.kv'),'utf8'),0]);
cases.push(['prodTwoDw',edit({N:2}),0]);
cases.push(['threeMeta12GB',fs.readFileSync(path.join(root,'scenarios/three-meta-4cpu-12gb/input.kv'),'utf8'),0]);
const singleBase=fs.readFileSync(path.join(root,'scenarios/single-meta-4cpu-8gb/input.kv'),'utf8');
function loadProfile(values){let s=singleBase;for(const [k,v] of Object.entries({CPU:8,RAM_GB:24,L_user:500,L_sys:50,P_pg:500,...values}))s=s.replace(new RegExp('^'+k+'=.*$','m'),'')+'\n'+k+'='+v+'\n';return s;}
const loadCases=[
 ['load150one',{N:1,A_peak:150},0,225,204,256],
 ['load300two',{N:2,A_peak:300},0,225,204,256],
 ['load301two',{N:2,A_peak:301},0,226,204,256],
 ['load20one',{N:1,A_peak:20},0,30,204,256],
 ['rounded61',{N:1,A_peak:61},0,92,204,256],
 ['minIdleFloor',{N:10,A_peak:1,MIN_IDLE:3},0,3,204,256],
 ['positiveFloor',{N:10,A_peak:0,MIN_IDLE:0},0,1,204,256],
 ['reserve100',{N:2,A_peak:101,LOAD_RESERVE_PCT:100},0,101,204,256],
 ['reserveStillCheckedAgainstPG',{N:2,A_peak:100,P_pg:200,LOAD_RESERVE_PCT:100},3,100,204,256],
 ['reserveBelowMinimum',{LOAD_RESERVE_PCT:49},2],
 ['reserveOverflow',{A_peak:2147483647,LOAD_RESERVE_PCT:2147483647},2],
 ['roleTooSmall',{N:1,A_peak:150,L_user:200},3,225,204,256],
 ['budgetTooSmall',{N:2,A_peak:300,P_pg:400},3,225,204,256],
 ['overrideTooSmall',{N:1,A_peak:150,class_main_user:90},3,90,204,256],
 ['overrideEnough',{N:1,A_peak:150,class_main_user:250},0,250,204,256],
 ['legacySkewIgnored',{N:1,A_peak:150,LB_SKEW:10},0,225,204,256]
];
for(const [name,values,rc] of loadCases) cases.push([name,loadProfile(values),rc]);
cases.push(['envless','N=2\nCPU=4\nRAM_GB=8\nL_user=100\nP_pg=100\nA_peak=10\n',2]);
const secondDb = 'jdbc:postgresql://data.example:5432/navigator';
const mainDb = api.parseProfile(singleBase).vars.env_1_url;
const resourceCases = [
  {name:'separateTq', values:{L_sys:15,env_2_url:secondDb,env_2_class:'value'}, tq:[[mainDb,10,'ok'],[secondDb,10,'ok']], workerWarning:false},
  {name:'sharedTq', values:{L_sys:15,env_2_url:mainDb,env_2_class:'value'}, tq:[[mainDb,20,'warn']], workerWarning:false},
  {name:'unknownTq', values:{L_sys:'-',env_2_url:secondDb,env_2_class:'document'}, tq:[[mainDb,10,'warn']], workerWarning:false},
  {name:'zeroTq', values:{L_sys:'-',class_main_tq:0}, tq:[], workerWarning:false},
  {name:'oneCoreUnderLoad', values:{CPU:1,RAM_GB:2,A_peak:150}, tq:[[mainDb,10,'ok']], workerWarning:true, workerFailure:true},
  {name:'scaleOutHelps', values:{CPU:8,RAM_GB:24,A_peak:150}, tq:[[mainDb,10,'ok']], workerWarning:true}
];
for (const c of resourceCases) cases.push([c.name,loadProfile(c.values).replace(/^LB_SKEW=.*$/m,''),c.workerFailure?3:0]);
const previewBase=fs.readFileSync(path.join(root,'scenarios/single-preview-4cpu-8gb/input.kv'),'utf8');
const previewCases=[
 ['previewOnly',previewBase,30,40],
 ['previewAutoMain',previewBase.replace(/^shard_1_isMain=true$/m,''),30,40],
 ['previewTwoNodes',previewBase.replace(/^N=1$/m,'N=2'),15,50],
 ['previewPeak150',previewBase.replace(/^A_peak=20$/m,'A_peak=150'),225,235],
 ['previewTwoNodesPeak150',previewBase.replace(/^N=1$/m,'N=2').replace(/^A_peak=20$/m,'A_peak=150'),113,246]
];
for(const [name,profile] of previewCases) cases.push([name,profile,0]);
const tenDwBase=fs.readFileSync(path.join(root,'scenarios/ten-meta-two-data-shards/input.kv'),'utf8');
const multiShardCases=[
 ['tenDwDemo',tenDwBase,90,1000,204,256],
 ['twelveDwDemo',tenDwBase.replace(/^N=10$/m,'N=12'),75,1020,204,256],
 ['twentyDwReserve50',tenDwBase.replace(/^N=10$/m,'N=20'),45,1100,204,256],
 ['twentyDwReserve100',tenDwBase.replace(/^N=10$/m,'N=20')+'LOAD_RESERVE_PCT=100\n',60,1400,204,256],
 ['tenDwHighPeak',tenDwBase.replace(/^A_peak=600$/m,'A_peak=900'),135,1450,204,256],
 ['twelveDwHighPeak',tenDwBase.replace(/^N=10$/m,'N=12').replace(/^A_peak=600$/m,'A_peak=900'),113,1476,204,256]
];
for(const [name,profile] of multiShardCases) cases.push([name,profile,0]);
const twentyDwBase=tenDwBase.replace(/^N=10$/m,'N=20');
cases.push(['userLimit930',twentyDwBase.replace(/^L_user=1500$/m,'L_user=930'),0]);
cases.push(['userLimit899',twentyDwBase.replace(/^L_user=1500$/m,'L_user=899'),3]);
cases.push(['legacyBulkheadSettings',twentyDwBase+'BULKHEAD_BG_RESERVE=140\nWORKER_BH_F=150\nWORKER_HOT_F=999\n',0]);
const commandShareCases=[
 ['command80',edit({CALL_COMMAND_WORKER_PCT:80}),204,256,80],
 ['command60',edit({CALL_COMMAND_WORKER_PCT:60}),153,256,60],
 ['command40',edit({CALL_COMMAND_WORKER_PCT:40}),102,256,40],
 ['command100',edit({CALL_COMMAND_WORKER_PCT:100}),256,256,100],
 ['command01',edit({CALL_COMMAND_WORKER_PCT:'01',A_peak:10}),2,256,1],
 ['commandMinimum',loadProfile({CPU:1,A_peak:0,WORKER_HOT_F:0,CALL_COMMAND_WORKER_PCT:1}),1,64,1]
];
for(const [name,profile] of commandShareCases) cases.push([name,profile,0]);
for(const value of ['0','101','-1','60.5','abc','','1e2']) cases.push(['invalidCommand'+value,edit({CALL_COMMAND_WORKER_PCT:value}),2]);
const workerPresetCases = [
 [1,64,2,51], [2,128,4,102], [3,192,6,153], [4,256,8,204], [8,256,16,204], [16,256,32,204]
];
for (const [cpu] of workerPresetCases) cases.push(['workerPreset'+cpu,loadProfile({CPU:cpu,A_peak:20}),0]);
const admissionCases = [
 ['multiSingleDbPeak600',tenDwBase,113,'Проверка Bulkhead',/90 вызовов.*Одновременные пики/],
 ['multiSingleDbPeak1800',tenDwBase.replace('A_peak=600','A_peak=1800').replace('L_user=1500','L_user=9000').replace('P_pg=1600','P_pg=10000'),338,'Потоки DW:',/дефицит 66.*минимум 14 DW/],
 ['legacyPeakIgnored',tenDwBase+'CALL_COMMAND_PEAK=1800\n',113,'Проверка Bulkhead',/90 вызовов/],
 ['oneCallAtOnePercent',loadProfile({CPU:1,A_peak:1,N:2,CALL_COMMAND_WORKER_PCT:1}),1,'Проверка Bulkhead',/минимум 1 worker/],
 ['peakShare60',loadProfile({A_peak:120,CALL_COMMAND_WORKER_PCT:60}),300,'Потоки DW:',/дефицит 27.*минимум 2 DW/],
 ['peakAtCap',loadProfile({A_peak:136}),255,'Проверка Bulkhead',/204 вызовов/],
 ['peakAboveCap',loadProfile({A_peak:137}),258,'Потоки DW:',/дефицит 2/],
 ['baseAtCap',loadProfile({A_peak:204}),383,'Потоки DW:',/базовый пик 204 вызовов на DW укладывается/],
 ['baseAboveCap',loadProfile({A_peak:205}),385,'Потоки DW:',/базовый пик 205 вызовов на DW выше лимита Bulkhead=204/,3],
 ['prodPeak456OneDw',edit({N:1,A_peak:456,L_user:1000,P_pg:1000,L_sys:100,A_HOLD_MAX_MS:0}),855,'Потоки DW:',/базовый пик 456.*684 вызовов.*дефицит 480.*минимум 4 DW/,3],
 ['prodPeak456FourDw',edit({N:4,A_peak:456,L_user:1000,P_pg:1000,L_sys:100,A_HOLD_MAX_MS:0}),214,'Проверка Bulkhead',/171 вызовов.*покрывает этот сценарий/]
];
for (const [name,profile, , , ,rc=0] of admissionCases) cases.push([name,profile,rc]);
const combinedCapacityCases = [
  {name:'prodPeak456AfterNodeLoss', nodes:3, budget:1000, rc:0, perDw:228, admission:'warn', dbBudgetFailures:0},
  {name:'prodPeak456PgBudgetBelowNeed', nodes:4, budget:723, rc:3, perDw:171, admission:'ok', dbBudgetFailures:2},
  {name:'prodPeak456PgBudgetAtNeed', nodes:4, budget:724, rc:0, perDw:171, admission:'ok', dbBudgetFailures:0},
];
for (const c of combinedCapacityCases) {
  cases.push([c.name,edit({N:c.nodes,A_peak:456,L_user:1000,P_pg:c.budget,L_sys:100,A_HOLD_MAX_MS:0}),c.rc]);
}
const timeoutCases = [
  ['timeoutBelowPortal',60000,undefined,'65000 мс. Эта сумма ниже ориентира Portal'],
  ['timeoutAtPortal',115000,undefined,'120000 мс. Эта сумма равна ориентиру Portal'],
  ['timeoutAbovePortal',120000,undefined,'125000 мс. Эта сумма превышает ориентир Portal'],
  ['timeoutZeroBaseline',0,120000,'Базовый SQL-таймаут задан как 0'],
];
for (const [name,baseline,command,] of timeoutCases) {
 const settings={STMT_TIMEOUT_MS:baseline};
 if (command!==undefined) settings.STMT_TIMEOUT_CMD_MAX_MS=command;
 cases.push([name,loadProfile(settings),0]);
}
const specialShardName='Мета: "основной" (O’Neil)  C:\\tmp\\dw';
const specialJdbcUrl='jdbc:postgresql://meta-db.example:5432/navigator?ApplicationName=C:\\tmp\\dw|meta';
cases.push(['yamlQuotedStrings',loadProfile({shard_1_name:specialShardName,env_1_url:specialJdbcUrl}),0]);
cases.push(['yamlStringLooksBoolean',loadProfile({shard_1_name:'true'}),0]);
const inheritedSettings={class_main_user:'45',MIN_IDLE:'10',CPU:'1',L_user:'0',shard_1_name:'Из окружения',shard_1_document_env:'1'};
cases.push(['ignoreInheritedProfileSettings',loadProfile({A_peak:20}),0,inheritedSettings]);
cases.push(['explicitPoolFromProfile',loadProfile({A_peak:20,class_main_user:35}),0,inheritedSettings]);
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'dw-parity-'));
function norm(s){return s.split('\n').filter(x=>!x.startsWith('#')).join('\n').trim();}
try{
 for(const [name,text,expected,inherited] of cases){
  const dir=path.join(temp,name);fs.mkdirSync(dir);const f=path.join(dir,'input.kv');fs.writeFileSync(f,text);
  const sh=cp.spawnSync('/bin/bash',[path.join(root,'calc/dw_calc.sh'),'--profile',f,'--outdir',dir],
    {encoding:'utf8',env:inherited ? {...process.env,...inherited} : process.env});
  assert.equal(sh.status,expected,name+': bash '+sh.stderr);
  let p,m,error;try{p=api.parseProfile(text);m=api.compute({...p.vars,keyList:p.keyList});}catch(e){error=e;}
  const rc=error?2:m.checks.some(c=>c.sev==='fail')?3:0;assert.equal(rc,expected,name+': JS '+error);
  if(!error){
   if (name==='prodTwoDw') {
    assert.deepStrictEqual(m.envs.map(e=>e.user),[117,117,30],'ПРОМ: two DW use automatic main/value pools');
    assert.deepStrictEqual(m.instanceBlocks.map(b=>b.nominalAll),[314,254],'ПРОМ: ceilings for two DW');
   }
   const commandCase=commandShareCases.find(c=>c[0]===name);
   if(commandCase){
    assert.deepEqual([m.bulkhead,m.worker,m.commandWorkerPct],commandCase.slice(2),name+': chosen worker share');
    const baseline=api.compute({...p.vars,CALL_COMMAND_WORKER_PCT:'80',keyList:p.keyList});
    for(const emit of ['emitSharding','emitUndertow','emitJvm']) assert.equal(api[emit](m,'input',p.vars,p.keyList),api[emit](baseline,'input',p.vars,p.keyList),name+': only admission changes');
    const check=m.checks.find(c=>c.html.startsWith('callCommandJson:'));
    assert(fs.readFileSync(path.join(dir,'report.generated.md'),'utf8').includes(check.html),name+': report matches JS');
   }
   const expectedLoad=loadCases.find(c=>c[0]===name);
   if(expectedLoad) assert.deepEqual([m.envs[0].user,m.bulkhead,m.worker],expectedLoad.slice(3),name+': sizing');
   const addedPresets={6:['3840m','512m','512m'],12:['7680m','512m','1g'],24:['15g','512m','1g']};
   if(addedPresets[m.RAM_GB]) assert.deepEqual(m.jvm,addedPresets[m.RAM_GB],name+': JVM policy');
   for(const [file,emit] of [['sharding-properties.generated.yml','emitSharding'],['resilience4j.generated.yml','emitResilience'],['undertow.generated.yml','emitUndertow'],['jvm-launch.generated.sh','emitJvm']])assert.equal(norm(api[emit](m,'input',p.vars,p.keyList)),norm(fs.readFileSync(path.join(dir,file),'utf8')),name+': '+file);
   const report=fs.readFileSync(path.join(dir,'report.generated.md'),'utf8');
   const timeoutCase=timeoutCases.find(c=>c[0]===name);
   if (timeoutCase) {
    const estimate=report.split('\n').find(line=>line.startsWith('> Одно ожидание JDBC')||line.startsWith('> Базовый SQL-таймаут'));
    assert(estimate && estimate.includes(timeoutCase[3]),name+': correct comparison in Bash');
    assert(api.buildReportMarkdown(m).includes(estimate),name+': same comparison in browser download');
    assert(api.buildReportHtml(m).includes(estimate.slice(2)),name+': same comparison in browser card');
   }
   if (name==='yamlQuotedStrings'||name==='yamlStringLooksBoolean'||inherited) {
    const yaml=fs.readFileSync(path.join(dir,'sharding-properties.generated.yml'),'utf8');
    const shardName=yaml.split('  shards:\n')[1].match(/^      name: (.*)$/m)[1];
    assert.equal(JSON.parse(shardName),p.vars.shard_1_name||'Шард 1',name+': name round-trip as string');
    if (name==='yamlQuotedStrings') {
     const url=yaml.match(/^      dbUrl: (.*)$/m)[1];
     assert.equal(JSON.parse(url),specialJdbcUrl,name+': URL round-trip as string');
     assert(report.includes(specialJdbcUrl),name+': URL preserved in report grouping');
    }
    if (inherited) {
     assert.equal(m.envs[0].user,name==='explicitPoolFromProfile'?35:30,name+': profile decides pool size');
     assert.doesNotMatch(yaml,/^        DOCUMENT:/m,name+': shell does not add shard links');
    }
   }
   const combinedCapacity=combinedCapacityCases.find(c=>c.name===name);
   if (combinedCapacity) {
    assert.deepStrictEqual(m.envs.filter(e=>e.cls!=='document').map(e=>e.user),[combinedCapacity.perDw,combinedCapacity.perDw],name+': pools after resizing the fleet');
    const admission=m.checks.find(c=>c.html.includes('Проверка Bulkhead при пике'));
    assert.equal(admission.sev,combinedCapacity.admission,name+': application admission');
    assert(report.includes(admission.html),name+': admission check in Bash');
    const pgFailures=m.checks.filter(c=>c.sev==='fail'&&c.html.startsWith('Нагрузка с запасом + TQ:'));
    assert.equal(pgFailures.length,combinedCapacity.dbBudgetFailures,name+': database budget is independent of Bulkhead');
    for (const failure of pgFailures) assert(report.includes('**FAIL:** '+failure.html),name+': database budget failure in Bash');
    if (name==='prodPeak456PgBudgetAtNeed') {
     const budgetWarnings=m.checks.filter(c=>c.sev==='warn'&&c.html.startsWith('Общий бюджет:'));
     assert.equal(budgetWarnings.length,1,name+': nominal cap on metadata may still exceed budget');
     assert.match(budgetWarnings[0].html,/844 > P_pg=724/);
    }
   }
   if (name==='userLimit930' || name==='userLimit899') {
    const roleCheck=m.checks.find(c=>c.html.startsWith('Нагрузка USER:'));
    assert.equal(roleCheck.sev,name==='userLimit930'?'ok':'fail');
    assert.match(roleCheck.html,/требуется 900 с запасом 50%/);
    assert(report.includes(roleCheck.html),name+': same role check in Bash and HTML');
    assert.doesNotMatch(report,/Статистическая оценка/);
   }
   if (name.startsWith('workerPreset')) {
    const [,worker,io,bulkhead]=workerPresetCases.find(c=>name==='workerPreset'+c[0]);
    assert.deepEqual([m.worker,m.io,m.bulkhead],[worker,io,bulkhead],name+': DW exception with 256 cap');
   }
   const peakCase=admissionCases.find(c=>c[0]===name);
   if (peakCase) {
    const [, ,required,prefix,pattern]=peakCase;
    assert.equal(m.workerRequired,required,name+': desired worker count');
    const check=m.checks.find(c=>c.html.startsWith(prefix));
    const severity = expected===3 ? 'fail' : prefix==='Проверка Bulkhead' ? 'ok' : 'warn';
    assert.equal(check.sev,severity,name+': severity');
    assert.equal(check.scope,'global');
    assert.match(check.html,pattern);
    assert(report.includes(check.html),name+': Bash/HTML check matches');
   }
   if (name==='legacyPeakIgnored') {
    const warning=m.checks.find(c=>c.html.startsWith('CALL_COMMAND_PEAK устарел'));
    assert.equal(warning.sev,'warn');
    assert(report.includes(warning.html),name+': old profile loads with an explanation');
   }
   const idleExamples={separateTq:[3,3],sharedTq:[6],unknownTq:[3,3],positiveFloor:[0],tenDwDemo:Array(6).fill(30),twentyDwReserve50:Array(6).fill(60)};
   if(idleExamples[name]){
    assert.deepEqual(m.instanceBlocks.map(b=>b.idleTarget),idleExamples[name],name+': idle targets by URL');
    for(const b of m.instanceBlocks){
     const section=report.split('## Инстанс: `'+b.url+'`')[1].split('\n## ')[0];
     assert(section.includes('| Открытые сессии в резерве (minIdle) | '+b.idleTarget+' (= '),name+': Bash idle target for '+b.url);
    }
   }
   if (name==='legacyBulkheadSettings') {
    assert.deepEqual([m.bulkhead,m.worker],[204,256],'legacy knobs cannot change the 80% rule');
    for(const key of ['BULKHEAD_BG_RESERVE','WORKER_BH_F','WORKER_HOT_F']){
     assert(m.checks.some(c=>c.sev==='warn'&&c.html.startsWith(key+' устарел')));
     assert(report.includes('**WARN:** '+key+' устарел'));
    }
   }
   const previewCase=previewCases.find(c=>c[0]===name);
   if(previewCase){
    assert.equal(m.envs[0].user,previewCase[2],name+': USER pool');
    assert.equal(m.instanceBlocks[0].nominalAll,previewCase[3],name+': connection ceiling');
    const yaml=fs.readFileSync(path.join(dir,'sharding-properties.generated.yml'),'utf8');
    assert.equal((yaml.match(/isMain: true/g)||[]).length,1,name+': one main shard');
    assert.match(yaml,/env:\n        PREVIEW: 1\n/,name+': link to PREVIEW environment');
    assert.doesNotMatch(yaml,/^ +(?:TARGET|DOCUMENT):/m,name+': no other links');
   }
   const multiShardCase=multiShardCases.find(c=>c[0]===name);
   if(multiShardCase){
    const [, ,pool,total,bulkhead,worker]=multiShardCase;
    assert.deepEqual(m.envs.map(e=>e.user),Array(6).fill(pool),name+': six USER pools');
    assert.deepEqual(m.instanceBlocks.map(i=>i.nominalAll),Array(6).fill(total),name+': six separate PG budgets');
    assert.equal(new Set(m.instanceBlocks.map(i=>i.url)).size,6,name+': six distinct database addresses');
    assert.equal(m.envs.find(e=>e.isMeta).id,'2',name+': metadata marker on main PREVIEW');
    assert.equal((report.match(/^## Инстанс:/gm)||[]).length,6,name+': six DB sections in Bash report');
    assert.deepEqual([m.bulkhead,m.worker],[bulkhead,worker],name+': admission and worker sizing');
    const shards=fs.readFileSync(path.join(dir,'sharding-properties.generated.yml'),'utf8')
      .split('  shards:\n')[1].split(/^    - nId: /m).slice(1);
    assert.equal(shards.length,3,name+': exactly three shards');
    shards.forEach((shard,index)=>{
     const id=index+1;
     assert.match(shard,new RegExp('^'+id+'\\n'));
     assert.match(shard,new RegExp('^        TARGET: '+(2*id-1)+'$','m'));
     assert.match(shard,new RegExp('^        PREVIEW: '+(2*id)+'$','m'));
     assert.equal(shard.includes('isMain: true'),id===1,name+': only metadata shard is main');
    });
   }
   const resources=resourceCases.find(c=>c.name===name);
   if(resources){
    const tqChecks=m.checks.filter(c=>c.html.startsWith('TASK_QUEUE:'));
    assert.deepEqual(tqChecks.map(c=>[c.scope,Number(c.html.match(/потолок (\d+)/)[1]),c.sev]),resources.tq,name+': TQ grouped by database');
    assert.equal((report.match(/TASK_QUEUE: потолок/g)||[]).length,tqChecks.length,name+': Bash TQ check count');
    for(const c of tqChecks){
     const section=report.split('## Инстанс: `'+c.scope+'`')[1].split('\n## ')[0];
     assert(section.includes((c.sev==='warn'?'**WARN:** ':'✅ ')+c.html),name+': Bash TQ section');
    }
    const workerCheck=m.checks.find(c=>c.html.startsWith('Потоки DW:'));
    assert.equal(Boolean(workerCheck),resources.workerWarning,name+': worker warning');
    if(workerCheck){
     assert.equal(workerCheck.scope,'global',name+': worker check scope');
     const severity=resources.workerFailure?'fail':'warn';
     assert.equal(workerCheck.sev,severity,name+': worker severity');
     assert(report.includes('**'+severity.toUpperCase()+':** '+workerCheck.html),name+': Bash/HTML worker check matches');
     assert(workerCheck.html.includes(name==='oneCoreUnderLoad'?'минимум 5 DW':'дефицит 21'),name+': scaling advice');
    }
   }
  }
 }
 const elements=new Map(),downloads=[];
 function element(id){if(!elements.has(id))elements.set(id,{value:'',textContent:'',innerHTML:'',hidden:false,disabled:false,children:[],events:{},onclick:null,addEventListener(n,f){this.events[n]=f},appendChild(c){this.children.push(c)},classList:{toggle(){}}});return elements.get(id);}
 const document={getElementById:element,querySelectorAll:()=>[],createElement:()=>({value:'',textContent:'',click(){downloads.push(this.download)}})};
 const url={createObjectURL:()=> 'blob:test',revokeObjectURL(){}};
 // статические опции select из разметки calculator.html (браузер парсит их из HTML)
 ['2','4','6','8','12','16','24','32','64'].forEach(v=>element('field-RAM_GB').appendChild({value:v,textContent:v+' ГБ'}));
 const ui=new Function('document','URL','Blob','setTimeout',js+';return {doCalc,syncFields,last:()=>LAST};')(document,url,Blob,()=>{});
 element('btnDlAll').onclick();assert.equal(downloads.length,5);assert(downloads.every(n=>n.startsWith('prod_')));
 element('profile').value='N=oops';ui.doCalc();assert.equal(ui.last(),null);assert.equal(element('pane-sharding').textContent,'');assert(element('btnDlAll').disabled);
 element('btnDlAll').onclick();element('btnDlSharding').onclick();assert.equal(downloads.length,5);
 const calcP=t=>{const p=api.parseProfile(t);return api.compute(Object.assign({},p.vars,{keyList:p.keyList}));};
 const mProd=calcP(prod),rhProd=api.buildReportHtml(mProd);
 const wProd=mProd.checks.filter(c=>c.sev==='warn').length,fProd=mProd.checks.filter(c=>c.sev==='fail').length;
 assert.deepStrictEqual([fProd,wProd],[0,4],'prod: номинал меты, две фоновые роли и измеренный холд');
 assert(rhProd.includes('<strong>'+fProd+' / '+wProd+'</strong><span>ошибок \/ замечаний<\/span>'),'prod: счётчик метрики сходится с checks');
 assert(!/class="tip"><button[^>]*\stitle=/.test(rhProd),'тултип "?" без нативного title (нет двойной подсказки)');
 const pProdVars=api.parseProfile(prod);
 assert(api.emitSharding(mProd,'prod',pProdVars.vars,pProdVars.keyList).includes('  shards:\n    # ВНИМАНИЕ: СВЯЗИ ШАРДОВ НИЖЕ'),'секция shards открывается капс-предупреждением о тестовом примере');
 const mBlk=calcP(edit({N:2,A_peak:200,IDLE_TIMEOUT_MS:1800000,MAX_LIFETIME_MS:600000})),rhBlk=api.buildReportHtml(mBlk);
 assert(rhBlk.includes('Блокирует: 1'),'общие настройки: бейдж блокирующей ошибки виден на карточке');
 element('profile').value=prod;ui.doCalc();
 assert.equal(element('statusChip').textContent,'Есть замечания: '+wProd,'чип результата показывает счётчик замечаний');
 element('profile').events.input();assert.equal(ui.last(),null);assert(element('btnDlSharding').disabled);
 element('profile').value=loadProfile({CPU:1,RAM_GB:2,A_peak:150}).replace(/^LB_SKEW=.*$/m,'');
 ui.doCalc();
 assert.equal(element('statusChip').textContent,'Нужно исправить: 1','worker failure is visible in overall status');
 assert(element('pane-report').innerHTML.includes('Bulkhead не покрывает даже базовый пик'),'worker failure is visible in report');
 element('profile').value='N=2\nCPU=8\nRAM_GB=48\nL_user=500\nL_sys=50\nP_pg=500\nA_peak=20\nA_HOLD_MAX_MS=1000\nenv_1_url=jdbc:postgresql://h2:5432/db\nenv_1_class=main\nenv_1_isMeta=true\nshard_1_target_env=1\nshard_1_preview_env=1\n';
 ui.syncFields();
 assert.equal(element('field-RAM_GB').value,'48','RAM_GB вне таблицы виден в select, а не потерян');
 assert(element('field-RAM_GB').children.some(o=>o.value==='48'&&/вне списка §2\.1/.test(o.textContent)),'опция вне таблицы помечена в списке');
 ui.doCalc();
 assert(!element('errBox').hidden&&/§2\.1/.test(element('errBox').textContent),'движок отклоняет RAM_GB вне таблицы при расчёте');
 console.log('PARITY PASS: '+cases.length+' profiles; 4 generated configs compared; stale UI, counters, tooltips, 5 downloads, envless profile and out-of-table RAM_GB checked');
}finally{fs.rmSync(temp,{recursive:true,force:true});}
