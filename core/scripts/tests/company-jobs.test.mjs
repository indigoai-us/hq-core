// hq-core: public
import test from 'node:test';
import { EventEmitter } from 'node:events';
import { deadlineApiCall, processExists } from '../lib/company-jobs.mjs';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { setTimeout as delay } from 'node:timers/promises';
import { createRequire } from 'node:module';
import { NOT_DUE_FALLBACK_MS, NOT_DUE_PAST_HOLD_MS, NOT_DUE_HOLD_MAX_MS, RECONCILE_SNAPSHOT_FRESH_MS } from '../lib/company-jobs.mjs';
import { CompanyRunner, Ledger, validateConfig, Refusal, calendars, occurrencesSince, contentDigest, acceptedJob, options, bounded, machineEnvironment, serviceTimeoutSeconds, transientCommand, runLockTtlMs, refreshMachineTokens, processStatus, jobRunUnitsActive, writeServiceEnvironment, secretRuntimeDirectory, prepareServiceMaterial, releaseSecretsAfterActive, runnerUnitAlive, serviceUnitActive, secretSourcesReady, sweepStaleSecretDirs, MACHINE_TOKEN_BUDGET_MS, COMPANY_API_BUDGET_MS, classifySessionResponse, usageLimitRefusal, JOB_OUTCOME_INSTRUCTION, jobEnvironment, machineSessionEnvironment, machineSessionDocument, MACHINE_SESSION_FILE, sessionRuntimeDirectory, prepareSessionRoot, prepareSessionDir, writeMachineSessionFile, sweepStaleSessionDirs, hookEngineRequired, resolveHookEngine, SIGN_IN_RETRY_CODES, lockWaiterCap, CATCH_UP_RESERVE_MS, OWED_STATE_FRESH_MS, SIGN_IN_RETRY_FAST_MS, SIGN_IN_RETRY_SLOW_MS, SIGN_IN_BACKOFF_CODES, REFUSAL_RETRY_MS, MANUAL_SIGN_IN_RETRY_WINDOW_MS } from '../lib/company-jobs.mjs';
const require = createRequire(import.meta.url);
function pendingReport(f,id,now,metadata={}){
 const d={...f.delivery(id,new Date(now).toISOString()),requestedAt:new Date(now).toISOString()},key=f.r.ledger.claim(d,100,now);
 assert(key);
 f.r.ledger.finish(key,{runId:id,jobId:d.jobId,requestedAt:d.requestedAt,outcome:'succeeded',endedAt:d.firedAt,reportDelivered:false,reportAttempts:1,...metadata});
 return ()=>JSON.parse(f.r.ledger.db.prepare('SELECT receipt FROM runs WHERE run_id=?').get(id).receipt);
}
for(const refusal of [{status:400},{status:409,apiCode:'job_not_on_outpost'}])test(`permanent report refusal ${refusal.status} ${refusal.apiCode??''} stops retries`,async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),calls=0;const warnings=[];
 f.r.clock=()=>now;f.r.warn=line=>warnings.push(JSON.parse(line));
 const read=pendingReport(f,'permanent',now);
 f.r.api=async()=>{calls++;throw Object.assign(new Refusal('refused'),refusal);};
 await f.r.retryReports();assert.equal(read().reportGivenUp,true);
 assert.equal(read().reportGiveUpReason,refusal.apiCode??`http_${refusal.status}`);
 const file=path.join(f.c.stateDir,crypto.createHash('sha256').update('permanent').digest('hex')+'.json');
 assert.deepEqual(JSON.parse(fs.readFileSync(file,'utf8')),read());
 assert.equal(warnings.filter(w=>w.event==='report_gave_up'&&w.reason==='permanent_refusal').length,1);
 now+=3600000;await f.r.retryReports();assert.equal(calls,1);
});
for(const status of [401,403,404,429,500,503,null])test(`transient report failure ${status??'network'} retains retries`,async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),calls=0;
 f.r.clock=()=>now;f.r.warn=()=>{};const read=pendingReport(f,'transient',now);
 f.r.api=async()=>{calls++;throw Object.assign(new Error('offline'),{status});};
 await f.r.retryReports();assert.equal(read().reportGivenUp,undefined);
 now+=120000;await f.r.retryReports();assert.equal(calls,2);assert.equal(read().reportAttempts,3);
});
test('report age and preexisting attempt cap give up without an API call',async t=>{
 const f=fixture(t),now=Date.parse('2026-01-02T01:00:00Z');f.r.clock=()=>now;
 const old=pendingReport(f,'old',now-86400000),capped=pendingReport(f,'capped',now,{reportAttempts:10});
 f.r.api=async()=>assert.fail('terminal report sent');
 await f.r.retryReports();assert.equal(old().reportGiveUpReason,'age_limit');assert.equal(capped().reportGiveUpReason,'attempt_limit');
 assert.equal(old().reportGivenUp,true);assert.equal(capped().reportGivenUp,true);
});
test('accepted report with a failed local receipt write leaves the successful run successful',async t=>{
 const f=fixture(t),warnings=[],api=f.r.api;
 f.r.warn=line=>warnings.push(JSON.parse(line));
 f.r.api=async(op,body)=>{
  if(body.action==='report')f.r.ledger.receiptWrite=()=>{throw Object.assign(new Error('disk'),{code:'SQLITE_FULL'});};
  return api(op,body);
 };
 const receipt=await f.r.runDelivery(f.j,f.delivery());
 assert.equal(receipt.outcome,'succeeded');assert.equal(processStatus('run',receipt),0);
 assert(warnings.some(w=>w.event==='delivered_write_failed'&&w.accepted&&w.code==='SQLITE_FULL'));
});
test('accepted tenth report with failed ledger persistence remains unknown after restart',async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),calls=0;const warnings=[];
 f.r.clock=()=>now;f.r.warn=line=>warnings.push(JSON.parse(line));
 pendingReport(f,'tenth',now,{reportAttempts:9});
 f.r.api=async()=>{calls++;f.r.ledger.receiptWrite=()=>{throw new Error('disk full');};return {};};
 await f.r.retryReports();
 assert(warnings.some(w=>w.event==='delivered_write_failed'));
 assert(!warnings.some(w=>w.event==='report_gave_up'));
 now+=3600000;
 const restarted=new CompanyRunner(f.c,async()=>{calls++;assert.fail('attempt cap exceeded');},{clock:()=>now,warn:line=>warnings.push(JSON.parse(line))});
 t.after(()=>restarted.close());await restarted.retryReports();
 const receipt=JSON.parse(restarted.ledger.db.prepare('SELECT receipt FROM runs WHERE run_id=?').get('tenth').receipt);
 assert.equal(receipt.reportGiveUpReason,'report_delivery_unknown');assert.equal(receipt.reportDelivered,false);
 assert.equal(calls,1);assert(warnings.some(w=>w.event==='report_delivery_unknown'));
 assert(!warnings.some(w=>w.event==='report_gave_up'));
});
for(const status of [400,503])test(`known response ${status} clears pending outcome on tenth attempt`,async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),calls=0;const warnings=[];
 f.r.clock=()=>now;f.r.warn=line=>warnings.push(JSON.parse(line));
 const read=pendingReport(f,'known',now,{reportAttempts:9});
 f.r.api=async()=>{calls++;throw Object.assign(new Refusal('refused'),{status});};
 await f.r.retryReports();now+=3600000;await f.r.retryReports();
 assert.equal(read().reportOutcomePending,false);assert.equal(read().reportGiveUpReason,status===400?'http_400':'attempt_limit');
 assert.equal(calls,1);assert.equal(warnings.filter(w=>w.event==='report_gave_up').length,1);
 assert(!warnings.some(w=>w.event==='report_delivery_unknown'));
});
test('network failure retains pending outcome instead of claiming an attempt-limit failure',async t=>{
 const f=fixture(t),now=Date.parse('2026-01-02T01:00:00Z'),warnings=[];
 f.r.clock=()=>now;f.r.warn=line=>warnings.push(JSON.parse(line));
 const read=pendingReport(f,'network',now,{reportAttempts:9});
 f.r.api=async()=>{throw new Error('connection reset');};
 await f.r.retryReports();
 assert.equal(read().reportOutcomePending,true);assert.equal(read().reportDelivered,false);
 assert.equal(read().reportGiveUpReason,'report_delivery_unknown');
 assert(warnings.some(w=>w.event==='report_delivery_unknown'));
 assert(!warnings.some(w=>w.event==='report_gave_up'));
});
test('accepted tenth report keeps ledger acknowledgement if JSON mirror fails',async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),calls=0;const warnings=[];
 f.r.clock=()=>now;f.r.warn=line=>warnings.push(JSON.parse(line));
 const read=pendingReport(f,'mirror',now,{reportAttempts:9});
 const file=path.join(f.c.stateDir,crypto.createHash('sha256').update('mirror').digest('hex')+'.json');
 fs.mkdirSync(file);
 f.r.api=async()=>{calls++;return {};};
 await f.r.retryReports();now+=3600000;await f.r.retryReports();
 assert.equal(read().reportDelivered,true);assert.equal(read().reportOutcomePending,false);assert.equal(calls,1);
 assert(warnings.some(w=>w.event==='delivered_write_failed'));assert(!warnings.some(w=>w.event==='report_gave_up'));
});
test('age and attempt give-up journal and JSON match the ledger',async t=>{
 const f=fixture(t),now=Date.parse('2026-01-02T01:00:00Z'),warnings=[];
 f.r.clock=()=>now;f.r.warn=line=>warnings.push(JSON.parse(line));
 const old=pendingReport(f,'old',now-86400000),capped=pendingReport(f,'cap',now,{reportAttempts:10});
 await f.r.retryReports();
 for(const [id,read,reason] of [['old',old,'max_age'],['cap',capped,'attempt_limit']]){
  const file=path.join(f.c.stateDir,crypto.createHash('sha256').update(id).digest('hex')+'.json');
  assert.deepEqual(JSON.parse(fs.readFileSync(file,'utf8')),read());
  assert.equal(warnings.filter(w=>w.event==='report_gave_up'&&w.runId===id&&w.reason===reason).length,1);
 }
});
test('reconcile failure still retries reports after heartbeat and preserves the failure',async t=>{
 const f=fixture(t),now=Date.parse('2026-01-02T01:00:00Z'),events=[];
 f.r.clock=()=>now;const read=pendingReport(f,'pending',now);
 f.r.api=async(op,body)=>{events.push(body.action);if(body.action==='reconcile')throw new Refusal('offline');return {};};
 await assert.rejects(f.r.reconcile(),e=>e.code==='offline');
 assert.deepEqual(events,['heartbeat','reconcile','report']);assert.equal(read().reportDelivered,true);
});
test('retry failure does not replace an earlier reconcile failure',async t=>{
 const f=fixture(t),warnings=[];f.r.warn=line=>warnings.push(JSON.parse(line));
 f.r.reconcileJobs=async()=>{throw new Refusal('original_failure');};
 f.r.retryReports=async()=>{throw new Refusal('retry_failure');};
 await assert.rejects(f.r.reconcile(),e=>e.code==='original_failure');
 assert(warnings.some(w=>w.event==='report_retry_failed'&&w.code==='retry_failure'));
});
test('slow retries share 20 seconds after heartbeat and due starts and preserve leftovers',async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z');const start=now,events=[];
 f.r.clock=()=>now;f.r.warn=()=>{};
 const a=pendingReport(f,'a',now),b=pendingReport(f,'b',now),c=pendingReport(f,'c',now);
 const api=f.r.api;f.r.systemctl=args=>{if(args[0]==='start')events.push('start');};
 f.r.api=async(op,body,request)=>{
  if(body.action!=='report'){events.push(body.action);return api(op,body);}
  events.push('report');assert.equal(request.deadlineAt,start+20000);assert.equal(request.clock(),now);
  assert.equal(f.r.ledger.db.prepare('PRAGMA busy_timeout').get().timeout,0);
  now=Math.min(now+15000,request.deadlineAt);throw new Refusal('report_deadline');
 };
 await f.r.reconcile();
 assert.equal(now-start,20000);assert(events.indexOf('heartbeat')<events.indexOf('report'));
 assert(events.indexOf('start')>=0&&events.lastIndexOf('start')<events.indexOf('report'));
 assert.equal(a().reportAttempts,2);assert.equal(b().reportAttempts,2);assert.equal(c().reportAttempts,1);
 assert.equal(c().reportNextAt,undefined);assert.equal(f.r.ledger.db.prepare('PRAGMA busy_timeout').get().timeout,5000);
});
test('deadline API awaits worker termination on timeout without real timers',async()=>{
  let now=1000,fire,delay,cleared=false,worker,finishTermination,settled=false;
  class FakeWorker extends EventEmitter {
   constructor(source,options){super();worker=this;assert(!('deadlineAt' in options.workerData));}
   terminate(){this.terminated=true;return new Promise(resolve=>{finishTermination=resolve;});}
  }
  const call=deadlineApiCall({},'jobs',{action:'report'},{deadlineAt:21000,clock:()=>now,WorkerClass:FakeWorker,setTimer:(fn,ms)=>{fire=fn;delay=ms;return 7;},clearTimer:id=>{assert.equal(id,7);cleared=true;}});
  const rejected=assert.rejects(call,e=>e.code==='report_deadline').then(()=>{settled=true;});
  assert.equal(delay,20000);now=21000;fire();await Promise.resolve();
  assert(worker.terminated);assert(cleared);assert.equal(settled,false);
  finishTermination();await rejected;
});
test('deadline API does not start work after the shared deadline',async()=>{
 await assert.rejects(deadlineApiCall({},'jobs',{}, {deadlineAt:5,clock:()=>5,WorkerClass:class{constructor(){assert.fail('started expired call');}}}),e=>e.code==='report_deadline');
});
test('deadline API preserves permanent refusal fields and terminates on success and refusal',async()=>{
 for(const message of [{value:{ok:true}},{error:{code:'company_api_403',status:403,apiCode:'job_not_on_outpost'}}]){
  let worker,terminated=false;
  class FakeWorker extends EventEmitter {constructor(){super();worker=this;}async terminate(){terminated=true;}}
  const call=deadlineApiCall({},'jobs',{}, {deadlineAt:20,clock:()=>0,WorkerClass:FakeWorker,setTimer:()=>1,clearTimer:()=>{}});
  const checked=message.error?assert.rejects(call,e=>e.status===403&&e.apiCode==='job_not_on_outpost'):call;
  worker.emit('message',message);await checked;assert(terminated);
 }
});
test('processExists uses the real ESRCH and current process checks',()=>{
 assert.equal(processExists(2**31-1),false);
 assert.equal(processExists(process.pid),true);
});
test('waitForRunLock passes its custom budget to queue admission',async t=>{
 const f=fixture(t);f.c.lockWaitMs=12345;let seen;
 f.r.ledger.joinLockQueue=options=>{seen=options;return false;};
 assert.equal(await f.r.waitForRunLock('budget',120),null);
 assert.equal(seen.waitMs,12345);
});
test('main logs masked unexpected errors without a receipt reason',()=>{
 const script=new URL('../lib/company-jobs.mjs',import.meta.url);
 const result=spawnSync(process.execPath,[script.pathname,'run',path.join(os.tmpdir(),'missing-company-config-'+crypto.randomUUID())],{encoding:'utf8'});
 assert.equal(result.status,1);
 const diagnostics=result.stderr.split('\n').filter(line=>line.startsWith('{')).map(line=>JSON.parse(line));
 assert.equal(diagnostics.length,1);
 const message=diagnostics[0];
 assert.equal(message.code,'company_runner_error');
 assert.equal(message.errorClass,'Error');
 assert.equal(message.message,'Required file is missing');
 assert.equal(message.reason,undefined);
 assert(!JSON.stringify(message).includes(os.tmpdir()));
});
test('in-run unexpected errors reach the runner journal but not receipt reason',async t=>{
 const f=fixture(t),warnings=[];
 f.r.warn=line=>warnings.push(JSON.parse(line));
 f.r.providerSignIn=async()=>{throw new TypeError('ENOENT /private/secret');};
 const result=await f.r.runDelivery(f.j,f.delivery());
 assert.equal(result.errorCode,'execution_error');
 assert.equal(result.reason,undefined);
 assert(warnings.some(w=>w.event==='execution_error'&&w.errorClass==='TypeError'&&w.message==='Required file is missing'));
 assert(!JSON.stringify(warnings).includes('/private/secret'));
 assert(f.calls.filter(c=>c.action==='report').every(c=>c.reason===undefined));
});
test('unexpected runner diagnostics keep class and category without paths argv or short secrets',async()=>{
 const {runnerErrorDiagnostic}=await import('../lib/company-jobs.mjs');
 const error=new TypeError('ENOENT /customer/private.txt --password=short-secret');
 assert.deepEqual(runnerErrorDiagnostic(error),{errorClass:'TypeError',message:'Required file is missing'});
 assert.deepEqual(runnerErrorDiagnostic({name:'secret-name',message:'secret-message'}),{errorClass:'Error',message:'Unexpected error; message masked'});
 assert(runnerErrorDiagnostic(new Error('database is locked '+'x'.repeat(10000))).message.length<=500);
});
test('lock refusal preserves the local receipt when the history check fails',async t=>{
 const f=fixture(t),d=f.delivery();
 const file=path.join(f.c.stateDir,crypto.createHash('sha256').update(d.runId).digest('hex')+'.json');
 const previous=JSON.stringify({outcome:'succeeded',runId:d.runId});
 fs.writeFileSync(file,previous);
 f.r.ledger.settled=()=>{throw new Error('unavailable');};
 f.r.waitForRunLock=async()=>null;
 f.r.warn=()=>{};
 assert.equal((await f.r.runDelivery(f.j,d)).outcome,'succeeded');
 assert.equal(fs.readFileSync(file,'utf8'),previous);
 assert.equal(f.calls.filter(c=>c.action==='report').length,0);
 for(const outcome of ['failed','timeout','uncertain','blocked','skipped-precondition']){
   fs.writeFileSync(file,JSON.stringify({outcome,runId:d.runId,errorCode:'terminal'}));
   assert.equal((await f.r.runDelivery(f.j,d)).outcome,outcome);
   assert.equal(f.calls.filter(c=>c.action==='report').length,0);
 }
 fs.writeFileSync(file,JSON.stringify({outcome:'blocked',errorCode:'provider_not_signed_in'}));
 await f.r.runDelivery(f.j,d);
 assert.equal(f.calls.filter(c=>c.action==='report').length,1);
 fs.writeFileSync(file,JSON.stringify({outcome:'skipped_lock_busy',endedAt:'old'}));
 f.r.lastLockWait='lock_wait_expired';
 const skipped=await f.r.runDelivery(f.j,d);
 assert.equal(f.calls.filter(c=>c.action==='report').length,2);
 assert.equal(JSON.parse(fs.readFileSync(file,'utf8')).endedAt,skipped.endedAt);
 assert.equal(JSON.parse(fs.readFileSync(file,'utf8')).errorCode,'lock_wait_expired');
});
test('lock refusal replaces a malformed receipt atomically',async t=>{
 const f=fixture(t),d=f.delivery(),warnings=[];
 const file=path.join(f.c.stateDir,crypto.createHash('sha256').update(d.runId).digest('hex')+'.json');
 fs.writeFileSync(file,'{"outcome":');
 f.r.waitForRunLock=async()=>null;f.r.warn=line=>warnings.push(JSON.parse(line));
 const receipt=await f.r.runDelivery(f.j,d);
 assert.equal(receipt.outcome,'skipped_lock_busy');
 assert.deepEqual(JSON.parse(fs.readFileSync(file,'utf8')),receipt);
 assert(warnings.some(w=>w.event==='receipt_parse_failed'));
 assert.equal(f.calls.filter(c=>c.action==='report').length,1);
});
test('finished report failure survives restart and retries on reconcile with backoff',async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),fail=true;const sent=[],api=f.r.api;
 f.r.clock=()=>now;f.r.warn=()=>{};
 f.r.api=async(op,body)=>{if(body.action==='report'){sent.push(body);if(fail)throw new Error('offline');return {};}return api(op,body);};
 const result=await f.r.runDelivery(f.j,f.delivery());
 const read=()=>JSON.parse(f.r.ledger.db.prepare('SELECT receipt FROM runs WHERE run_id=?').get('run1').receipt);
 assert.equal(result.reportDelivered,false);assert.equal(read().reportAttempts,1);
 assert.equal(read().reportNextAt,now+60000);assert.equal(sent.length,1);
 f.r.ledger.close();f.r.ledger=new Ledger(f.c.stateDir);
 now+=59999;await f.r.reconcile();assert.equal(sent.length,1);
 now++;await f.r.reconcile();assert.equal(sent.length,2);
 assert.equal(read().reportAttempts,2);assert.equal(read().reportNextAt,now+120000);
 now+=119999;await f.r.reconcile();assert.equal(sent.length,2);
 fail=false;now++;await f.r.reconcile();assert.equal(sent.length,3);
 assert.equal(read().reportDelivered,true);
 assert(sent.every(body=>body.endedAt===sent[0].endedAt));
 const file=path.join(f.c.stateDir,crypto.createHash('sha256').update('run1').digest('hex')+'.json');
 assert.equal(JSON.parse(fs.readFileSync(file,'utf8')).reportDelivered,true);
 now+=7200000;await f.r.reconcile();assert.equal(sent.length,3);assert.equal(f.executed(),1);
});
test('report retries bound each cadence and stop at the hard attempt cap',async t=>{
 const f=fixture(t);let now=Date.parse('2026-01-02T01:00:00Z'),calls=0;f.r.clock=()=>now;f.r.api=async()=>{calls++;throw Object.assign(new Error('unavailable'),{status:503});};
 for(let i=0;i<12;i++){
  const d=f.delivery('report'+i,new Date(Date.parse('2026-01-02T01:00:00Z')+i*60000).toISOString());
  const key=f.r.ledger.claim(d,100,now);
  f.r.ledger.finish(key,{runId:d.runId,jobId:d.jobId,outcome:'succeeded',endedAt:d.firedAt,reportDelivered:false});
 }
 await f.r.retryReports();assert.equal(calls,10);
 await f.r.retryReports();assert.equal(calls,12);
 await f.r.retryReports();assert.equal(calls,12);
 for(let i=0;i<12;i++){now+=3600000;await f.r.retryReports();await f.r.retryReports();}
 const receipts=f.r.ledger.db.prepare("SELECT receipt FROM runs WHERE state='done'").all().map(r=>JSON.parse(r.receipt));
 assert(receipts.every(r=>r.reportAttempts===10&&r.reportGivenUp&&r.reportGiveUpReason==='attempt_limit'&&!r.reportDelivered));
 const stoppedCalls=calls;
 f.r.api=async()=>{calls++;return {};};now+=3600000;
 await f.r.retryReports();await f.r.retryReports();
 assert.equal(calls,stoppedCalls);
});
test('legacy receipts without explicit false delivery metadata are never replayed',async t=>{
 const f=fixture(t);let sent=0;f.r.clock=()=>Date.parse('2026-01-02T01:00:00Z');f.r.report=async()=>{sent++;return true;};
 for(const [i,metadata] of [{},{reportDelivered:null},{reportDelivered:false}].entries()){
  const d=f.delivery('legacy'+i,new Date(Date.parse('2026-01-02T01:00:00Z')+i*60000).toISOString());
  const key=f.r.ledger.claim(d,100,1);
  f.r.ledger.finish(key,{runId:d.runId,outcome:'succeeded',endedAt:d.firedAt,...metadata});
 }
 await f.r.retryReports();assert.equal(sent,1);
});
test('report acknowledgement cannot overwrite a newer receipt',async t=>{
 const f=fixture(t),d=f.delivery(),key=f.r.ledger.claim(d,100,1);
 const receipt={runId:d.runId,outcome:'succeeded',reportDelivered:false};f.r.ledger.finish(key,receipt);
 const saved=JSON.stringify(receipt),newer=JSON.stringify({...receipt,reportNextAt:9000});
 f.r.report=async()=>{f.r.ledger.db.prepare('UPDATE runs SET receipt=? WHERE run_id=?').run(newer,d.runId);return true;};
 assert.equal(await f.r.deliverSavedReport(receipt,saved),true);
 assert.equal(f.r.ledger.db.prepare('SELECT receipt FROM runs WHERE run_id=?').get(d.runId).receipt,newer);
});
test('waiter age expires despite liveness errors and respects custom wait budgets',t=>{
 const f=fixture(t),l=f.r.ledger;
 l.joinLockQueue({runId:'old',job:'old-job',cap:2,now:100,waitMs:120000,identityOf:()=> 'identity'});
 const unavailable=()=>{throw new Error('unavailable');};
 assert.equal(l.waiterCount(unavailable,125100),1);
 assert.equal(l.db.prepare('SELECT COUNT(*) AS n FROM lock_waiters').get().n,1);
 assert.equal(l.busyJobs(125101,unavailable).has('old-job'),false);
 l.db.prepare('INSERT INTO lock_waiters (run_id,pid,identity,since) VALUES (?,?,?,?)').run('legacy',99,'identity',100);
 assert.equal(l.firstInLine('new',unavailable,65101),true);
});
test('sign-in reclaim fences old owners and preserves execution admission after a crash', t=>{
 const f=fixture(t),d=f.delivery(),old=f.r.ledger.claim(d,100,1);
 f.r.ledger.finish(old,{outcome:'blocked',errorCode:'provider_not_signed_in'});
 assert.equal(f.r.ledger.claim({...d,acceptedRevision:'changed'},100,2),null);
 const retry=f.r.ledger.claim(d,100,2);assert(retry);
 assert.throws(()=>f.r.ledger.finish(old,{outcome:'blocked',errorCode:'provider_not_signed_in'}),/fenced/);
 f.r.ledger.executing(retry);
 f.r.ledger.db.prepare('UPDATE runs SET owner_identity=?').run('dead-owner');
 const recovered=f.r.ledger.claim(d,100,103);assert.equal(recovered.uncertain,true);
 f.r.ledger.finish(recovered,{outcome:'uncertain',errorCode:'supervisor_lost_after_admission'});
 assert.equal(f.r.ledger.claim(d,100,1000),null);
});
for (const code of ['provider_not_signed_in','provider_token_expiring','provider_credential_unsafe']) {
 test('sign-in recovery reclaims legacy completed '+code+' without waiting for TTL',async t=>{
  const f=fixture(t),d=f.delivery();
  const {Refusal}=await import('../lib/company-jobs.mjs');
  f.r.providerSignIn=async()=>{throw new Refusal(code);};
  assert.equal((await f.r.runDelivery(f.j,d)).outcome,'blocked');
  assert.equal(f.executed(),0);
  assert.equal(f.r.ledger.db.prepare('SELECT state FROM runs').get().state,'done');
  f.r.providerSignIn=async()=>null;
  assert.equal((await f.r.runDelivery(f.j,d)).outcome,'succeeded');
  assert.equal((await f.r.runDelivery(f.j,d)).outcome,'duplicate');
  assert.equal(f.executed(),1);
 });
}
function fixture(t){
 const dir=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'company-jobs-')));t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
 const c={companyUid:'cmp_test',companySlug:'test',machineUid:'out_test',outpostId:'outpost_cmp_test',instanceId:'i-test',attemptId:'attempt1',hqRoot:dir,stateDir:path.join(dir,'state'),unitDir:path.join(dir,'units'),configPath:path.join(dir,'config.json'),machineCredsFile:'/not-read',provider:'codex',sessionRuntimeDir:path.join(dir,'sessions')};
 const j={ownerKind:'company-outpost',companyUid:c.companyUid,agentUid:c.outpostId,jobId:'job_abc',acceptedRevision:'revision1',status:'active',prompt:'do work',target:{machineUid:c.machineUid,outpostId:c.outpostId,instanceId:c.instanceId,attemptId:c.attemptId},acceptedAt:'2026-01-01T00:00:00Z',schedule:{kind:'recurring',cron:'cron(0 9,17 * * ? *)',timezone:'America/Los_Angeles'}};
 j.contentDigest=contentDigest(j);
 const delivery=(runId='run1',firedAt='2026-01-02T01:00:00Z')=>({companyUid:c.companyUid,agentUid:c.machineUid,jobId:j.jobId,acceptedRevision:j.acceptedRevision,contentDigest:j.contentDigest,prompt:j.prompt,context:j.context,script:j.script,target:j.target,runId,firedAt});
 const calls=[];let executed=0,active=true;
 const api=async(op,body)=>{calls.push({op,...body});if(op==='secret')return {value:'SENTINEL_SECRET'};if(body.action==='reconcile')return {jobs:active?[j]:[],pending:[],recoverable:[]};return delivery();};
 const mints=[];
 api.machineTokens=async()=>{const n=mints.length+1;const tokens={idToken:['SYNTHETIC','ID',String(n),crypto.randomUUID()].join('-'),accessToken:['SYNTHETIC','ACCESS',String(n),crypto.randomUUID()].join('-'),refreshToken:'',expiresAt:Date.now()+3600000,tokenType:'Bearer'};mints.push(tokens);return tokens;};
 api.machineIdentity=()=>({username:'out-test@outposts.example.test',clientId:'client1',region:'us-east-1',entityType:'company-outpost',entityUid:c.machineUid,secret:'MUST_NEVER_LEAVE_RUNNER'});
 const units=[];const r=new CompanyRunner(c,api,{systemctl:args=>units.push(args),execute:async()=>{executed++;return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};}});t.after(()=>r.close());
 return {dir,c,j,r,delivery,calls,units,mints,executed:()=>executed,disable:()=>{active=false;}};
}
test('twice daily accepted job installs two timezone timers; disable removes only owned units',async t=>{
 const f=fixture(t);await f.r.reconcile();const files=fs.readdirSync(f.c.unitDir);assert.equal(files.filter(s=>s.endsWith('.timer')).length,2);
 assert.match(fs.readFileSync(path.join(f.c.unitDir,'hq-company-job-job_abc-0.timer'),'utf8'),/09:00:00 America\/Los_Angeles/);
 assert.match(fs.readFileSync(path.join(f.c.unitDir,'hq-company-job-job_abc-1.timer'),'utf8'),/17:00:00 America\/Los_Angeles/);
 fs.writeFileSync(path.join(f.c.unitDir,'hq-job-personal.timer'),'keep');f.disable();await f.r.reconcile();assert.deepEqual(fs.readdirSync(f.c.unitDir),['hq-job-personal.timer']);assert(f.units.some(a=>a[0]==='disable'));
});
test('duplicate delivery executes once across ledger restart and after expiry',async t=>{const f=fixture(t);assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'succeeded');assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'duplicate');const l=new Ledger(f.c.stateDir);assert.equal(l.claim(f.delivery(),1,Date.now()+99999999),null);l.close();assert.equal(f.executed(),1);});
test('SECOND02 producer-accepted cron whitespace reconciles and coalesces consistently',async t=>{
 const f=fixture(t);for(const cron of ['cron( 0 9 * * ? * )','  cron(0 9 * * ? *)  ','cron(\t0\t9 * * ? *\t)']){
  f.j.schedule={kind:'recurring',cron,timezone:'UTC'};f.j.contentDigest=contentDigest(f.j);
  assert.deepEqual(calendars(f.j.schedule),['*-*-* 09:00:00 UTC']);
  assert.equal(occurrencesSince(f.j,Date.parse('2026-01-01T00:00:00Z'),Date.parse('2026-01-02T09:00:00Z')),2);
  assert.equal((await f.r.reconcile()).timers,1);
 }
});
test('producer-accepted rate whitespace and unit casing retain interval',async t=>{
 const f=fixture(t);f.j.schedule={kind:'recurring',cron:'rate( 2\tHOURS )',timezone:'UTC'};f.j.contentDigest=contentDigest(f.j);
 assert.deepEqual(calendars(f.j.schedule),['*-*-* *:*:00 UTC']);
 assert.equal(occurrencesSince(f.j,Date.parse(f.j.acceptedAt),Date.parse('2026-01-01T06:00:00Z')),3);
 assert.equal((await f.r.reconcile()).timers,1);
});
test('missed occurrences coalesce and historical scheduled recoverables do not replay',async t=>{const f=fixture(t);await f.r.runDelivery(f.j,f.delivery());const d=f.delivery('latest','2026-01-04T01:00:00Z');f.r.api=async(op,b)=>b.action==='reconcile'?{jobs:[f.j],pending:[],recoverable:[{jobId:f.j.jobId,revision:f.j.acceptedRevision,runId:'old1'}]}:b.action==='recover'?f.delivery('old1','2026-01-03T01:00:00Z'):d;await f.r.reconcile();await f.r.run(f.j.jobId,f.j.acceptedRevision);assert.equal(f.executed(),2);const row=f.r.ledger.db.prepare('SELECT receipt FROM runs WHERE run_id=?').get('latest');assert.equal(JSON.parse(row.receipt).coalesced,true);await f.r.reconcile();await f.r.run(f.j.jobId,f.j.acceptedRevision);assert.equal(f.executed(),2);});
test('distinct manual runs at same instant do not collapse',async t=>{const f=fixture(t);for(const id of ['manual1','manual2'])await f.r.runDelivery(f.j,{...f.delivery(id),requestedAt:'2026-01-02T01:00:00Z',requestedBy:'prs_admin'});assert.equal(f.executed(),2);});
for(const key of ['companyUid','machineUid','outpostId','instanceId','attemptId'])test(`rejects wrong ${key}`,async t=>{const f=fixture(t);const d=f.delivery();if(key==='companyUid')d[key]='cmp_foreign';else d.target={...d.target,[key]:'foreign'};await assert.rejects(()=>f.r.runDelivery(f.j,d));assert.equal(f.executed(),0);});
test('modified accepted content never executes',async t=>{const f=fixture(t);await assert.rejects(()=>f.r.runDelivery(f.j,{...f.delivery(),prompt:'tampered'}));assert.equal(f.executed(),0);});
test('unaccepted proposal and disabled definition cannot arm',t=>{const f=fixture(t);assert.throws(()=>acceptedJob(f.c,{...f.j,status:'paused'}));assert.throws(()=>acceptedJob(f.c,{...f.j,contentDigest:'bad'}));});
test('runtime secrets company scope, rotation, no persisted values and denial',async t=>{const f=fixture(t);f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);let value='ROTATED_ONE',seen=[];f.r.api=async(op,b)=>{assert.equal(op,'secret');assert.equal(b.secretName,'API_KEY');return {value};};f.r.execute=async(cmd,args,o)=>{seen.push(o.env.API_KEY);assert.equal(o.env.HQ_MACHINE_CREDS_FILE,undefined);assert.equal(o.env.HQ_MACHINE_TOKEN_STATE_DIR.startsWith(o.env.HOME+path.sep),true);assert.equal(o.env.HQ_MACHINE_AUTH_REQUIRED,'1');assert.equal(JSON.stringify(o.env).includes(f.c.stateDir),false);assert.equal(JSON.stringify(o.env).includes(f.c.machineCredsFile),false);return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};await f.r.runDelivery(f.j,f.delivery());value='ROTATED_TWO';await f.r.runDelivery(f.j,f.delivery('run2','2026-01-03T01:00:00Z'));assert.deepEqual(seen,['ROTATED_ONE','ROTATED_TWO']);f.r.api=async()=>{throw new Error('private backend error');};const result=await f.r.runDelivery(f.j,f.delivery('run3','2026-01-04T01:00:00Z'));assert.equal(result.outcome,'blocked');assert.equal(result.blockedSecret,'API_KEY');assert.equal(seen.length,2);for(const file of fs.readdirSync(f.c.stateDir)){assert(!fs.readFileSync(path.join(f.c.stateDir,file)).includes(Buffer.from('ROTATED_')));}});
test('claims reclaim abandoned admission with TTL, completed receipts persist',t=>{const f=fixture(t),d=f.delivery();const key=f.r.ledger.claim(d,100,100);assert(key);f.r.ledger.db.prepare('UPDATE runs SET owner=?').run(2147483647);assert.equal(f.r.ledger.claim(d,100,199),null);assert(f.r.ledger.claim(d,100,200));});
test('expired live owner does not overlap; interrupted execution is uncertain, not retried',t=>{const f=fixture(t),d=f.delivery();const key=f.r.ledger.claim(d,100,100);assert.throws(()=>f.r.ledger.claim(d,100,200),/owner_alive/);f.r.ledger.executing(key);f.r.ledger.db.prepare('UPDATE runs SET owner=?').run(2147483647);assert.equal(f.r.ledger.claim(d,100,200).uncertain,true);});
test('complete fingerprint emitted on failure',async t=>{const f=fixture(t);f.r.execute=async()=>({code:124,text:''});const r=await f.r.runDelivery(f.j,f.delivery());for(const k of ['jobId','revision','runId','scheduledAt','startedAt','endedAt','executionPrincipal','machine','outcome','outputLocation'])assert(r[k],k);assert.equal(r.outcome,'timeout');assert.match(fs.readFileSync(r.outputLocation,'utf8'),/executionFingerprint/);});
function fixtureProcessExited(pid) {
  try {
    process.kill(pid, 0);
  } catch (error) {
    if (error.code === 'ESRCH') return true;
    throw error;
  }
  if (process.platform === 'linux') {
    try {
      return /\) Z /.test(fs.readFileSync(`/proc/${pid}/stat`, 'utf8'));
    } catch (error) {
      if (error.code === 'ENOENT') return true;
      throw error;
    }
  }
  const status = spawnSync('/bin/ps', ['-o', 'stat=', '-p', String(pid)], { encoding: 'utf8' });
  if (status.error) throw status.error;
  if (status.status === 1 && !status.stdout.trim() && !status.stderr.trim()) return true;
  assert.equal(status.status, 0, 'could not read the test grandchild process state');
  return status.stdout.trimStart().startsWith('Z');
}

test('portable bounded process group kills grandchild ignoring TERM', { timeout: 20000 }, async () => {
  let text = '';
  const deadline = performance.now() + 3000;
  const result = await bounded('/bin/bash', ['-c', "trap '' TERM; sleep 30 & echo $!; wait"], {
    timeout: 150,
    output: chunk => { text += chunk; },
  });
  assert.equal(result.code, 124);
  assert(performance.now() < deadline, 'bounded runner exceeded the elapsed-time limit');
  const pid = Number(text.trim());
  assert(Number.isInteger(pid) && pid > 1);

  // Linux can close the stdio pipes before it publishes the final exit state.
  let exited = fixtureProcessExited(pid);
  while (!exited && performance.now() < deadline) {
    await delay(5);
    exited = fixtureProcessExited(pid);
  }
  assert(exited && performance.now() < deadline, 'grandchild is still live at the elapsed-time limit');
});
test('secret chunks are redacted from captured output',async()=>{const r=await bounded(process.execPath,['-e',"process.stdout.write('ABC');setTimeout(()=>process.stdout.write('DEFG'),20)"],{timeout:5000,redactions:['ABCDEFG']});assert.equal(r.text,'[REDACTED]');});
test('wildcard minutes remain every minute and weekly/rate/once render',()=>{assert.match(calendars({kind:'recurring',cron:'cron(* * * * ? *)',timezone:'UTC'})[0],/00,01,02/);const hour9=calendars({kind:'recurring',cron:'cron(* 9 * * ? *)',timezone:'UTC'});assert.equal(hour9.length,1);assert.deepEqual(hour9[0].split(' ')[1].split(':')[1].split(',').map(Number),Array.from({length:60},(_,i)=>i));assert.doesNotMatch(hour9[0],/09:00:00/);assert.match(calendars({kind:'recurring',cron:'cron(0 9 ? * MON-FRI *)',timezone:'UTC'})[0],/^Mon,Tue,Wed,Thu,Fri/);assert.equal(calendars({kind:'recurring',cron:'rate(12 hours)',timezone:'UTC'}).length,1);assert.match(calendars({kind:'once',at:'2026-01-01T00:00:00Z',timezone:'UTC'})[0],/UTC$/);});
test('unsafe run ids cannot escape the unit directory; a real pending id still arms',async t=>{
  const f=fixture(t);const runId='11111111-1111-4111-8111-111111111111';const escape='x/../../outside';
  f.r.api=async(_op,body)=>body.action==='reconcile'?{jobs:[f.j],pending:[{runId:escape,jobId:f.j.jobId,revision:f.j.acceptedRevision},{runId,jobId:f.j.jobId,revision:f.j.acceptedRevision}],recoverable:[{runId:'not a uuid',jobId:f.j.jobId,revision:f.j.acceptedRevision}]}:f.delivery();
  const outside=path.join(f.dir,'outside.service');
  assert.equal(path.normalize(path.join(f.c.unitDir,`hq-company-job-${f.j.jobId}-${escape}.service`)),outside);
  assert.equal(outside.startsWith(f.c.unitDir+path.sep),false);
  await f.r.reconcile();
  assert.equal(fs.existsSync(outside),false);
  const unit=path.join(f.c.unitDir,`hq-company-job-${f.j.jobId}-${runId}.service`);
  assert.match(fs.readFileSync(unit,'utf8'),new RegExp(runId));
  assert.equal(fs.readdirSync(f.c.unitDir).some(name=>name.includes('..')||name.includes('outside')),false);
});
test('unknown orphan units are removed and a dead user bus is not treated as removal',async t=>{
  const f=fixture(t);fs.mkdirSync(f.c.unitDir,{recursive:true,mode:0o700});const orphan=path.join(f.c.unitDir,'hq-company-job-old.timer');fs.writeFileSync(orphan,'stale');f.disable();
  f.r.systemctl=args=>{if(args[0]==='disable')throw new Error('Failed to disable unit: Unit file hq-company-job-old.timer does not exist.');};
  await f.r.reconcile();assert.equal(fs.existsSync(orphan),false);
  fs.writeFileSync(orphan,'stale');f.r.systemctl=()=>{throw new Error('Failed to connect to bus: No such file or directory');};
  await assert.rejects(()=>f.r.reconcile(),/bus/);assert.equal(fs.readFileSync(orphan,'utf8'),'stale');
});
test('invalid timeout and reserved secret env rejected',()=>{for(const timeoutSeconds of [0,-1,14401,'600'])assert.throws(()=>options({context:{companyJob:{timeoutSeconds}}}));assert.throws(()=>options({context:{companyJob:{secrets:['NODE_OPTIONS']}}}));});
test('API failure preserves timers and cannot execute cached content',async t=>{const f=fixture(t);await f.r.reconcile();const before=fs.readdirSync(f.c.unitDir);f.r.api=async()=>{throw new Error('offline');};await assert.rejects(()=>f.r.reconcile());assert.deepEqual(fs.readdirSync(f.c.unitDir),before);});
test('human auth is not inherited into the company process',t=>{const f=fixture(t);process.env.HQ_ACCESS_TOKEN='poison';const env=machineEnvironment(f.c);assert.equal(env.HQ_ACCESS_TOKEN,undefined);assert.equal(env.HQ_MACHINE_AUTH_REQUIRED,'1');delete process.env.HQ_ACCESS_TOKEN;});
test('configured API provider key is resolved through company broker for each run',async t=>{const f=fixture(t);f.c.providerSecret='CODEX_API_KEY';let key;f.r.execute=async(_c,_a,o)=>{key=o.env.CODEX_API_KEY;return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'succeeded');assert.equal(key,'SENTINEL_SECRET');assert(f.calls.some(c=>c.op==='secret'&&c.secretName==='CODEX_API_KEY'));f.r.api=async()=>{throw Error('denied');};assert.equal((await f.r.runDelivery(f.j,f.delivery('second','2026-01-03T01:00:00Z'))).outcome,'blocked');});
test('timer enable failure is surfaced',async t=>{const f=fixture(t);f.r.systemctl=()=>{throw new Error('no user manager');};await assert.rejects(()=>f.r.reconcile(),/user manager/);assert.equal(f.executed(),0);});
test('SEC01 log symlink cannot overwrite sentinel',async t=>{const f=fixture(t);const sentinel=path.join(f.dir,'sentinel');fs.writeFileSync(sentinel,'preserve');fs.symlinkSync(sentinel,path.join(f.c.stateDir,crypto.createHash('sha256').update('run1').digest('hex')+'.log'));await assert.rejects(()=>f.r.runDelivery(f.j,f.delivery()));assert.equal(fs.readFileSync(sentinel,'utf8'),'preserve');assert.equal(f.executed(),0);});
test('SEC01 state and SQLite symlinks are rejected',t=>{const f=fixture(t);const other=path.join(f.dir,'other');fs.mkdirSync(other,{mode:0o700});const link=path.join(f.dir,'link');fs.symlinkSync(other,link);assert.throws(()=>new Ledger(link),/symlink/);const sentinel=path.join(f.dir,'sentinel');fs.writeFileSync(sentinel,'preserve');fs.symlinkSync(sentinel,path.join(other,'runs.sqlite'));assert.throws(()=>new Ledger(other),/unsafe_ledger/);assert.equal(fs.readFileSync(sentinel,'utf8'),'preserve');});
test('SEC02 recycled live PID is reclaimable and old acquisition is fenced',t=>{const f=fixture(t),d=f.delivery();const old=f.r.ledger.claim(d,100,100);f.r.ledger.db.prepare('UPDATE runs SET owner_identity=?').run('old-boot:old-start');const current=f.r.ledger.claim(d,100,200);assert(current);assert.throws(()=>f.r.ledger.finish(old,{outcome:'bad'}),/fenced/);f.r.ledger.finish(current,{outcome:'succeeded'});});
test('SEC03 uncertain crash emits complete report and never repeats effect',async t=>{const f=fixture(t),d=f.delivery();const claim=f.r.ledger.claim(d,100,1);f.r.ledger.executing(claim);f.r.ledger.db.prepare('UPDATE runs SET owner_identity=?').run('old-boot:start');const result=await f.r.runDelivery(f.j,d);assert.equal(result.outcome,'uncertain');assert.equal(f.executed(),0);for(const k of ['jobId','revision','runId','scheduledAt','startedAt','endedAt','executionPrincipal','machine','outputLocation'])assert(result[k],k);assert.match(fs.readFileSync(result.outputLocation,'utf8'),/supervisor_lost_after_admission/);assert.equal(JSON.parse(f.r.ledger.db.prepare('SELECT receipt FROM runs').get().receipt).outcome,'uncertain');});
test('FINAL02 repeated recovery crashes preserve execution admission and never repeat effects',async t=>{
 const f=fixture(t),d=f.delivery(),claim=f.r.ledger.claim(d,1,1);f.r.ledger.executing(claim);
 for(let now=2;now<=4;now++){
  f.r.ledger.db.prepare('UPDATE runs SET owner_identity=?').run('dead-owner');
  const recovery=f.r.ledger.claim(d,1,now);assert.equal(recovery.uncertain,true);
  assert.equal(f.r.ledger.db.prepare('SELECT state FROM runs').get().state,'executing');
 }
 f.r.ledger.db.prepare('UPDATE runs SET owner_identity=?').run('dead-owner');
 const result=await f.r.runDelivery(f.j,d);assert.equal(result.outcome,'uncertain');assert.equal(f.executed(),0);
 assert(result.startedAt&&result.endedAt&&result.outputLocation);assert.equal((await f.r.runDelivery(f.j,d)).outcome,'duplicate');
});
test('FINAL03 successful session JSON stays valid with redacted stderr diagnostics',async t=>{
 const f=fixture(t);f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);
 let captured;f.r.execute=async(_command,_args,o)=>captured=await bounded(process.execPath,['-e',`process.stdout.write(JSON.stringify({disposition:'reply',text:'complete',outcome:'complete'}));process.stderr.write('recoverable hook diagnostic SENTINEL_');setTimeout(()=>process.stderr.write('SECRET'),20);`],{...o,scope:undefined,enterScope:false,enterService:false,systemctl:undefined});
 const result=await f.r.runDelivery(f.j,f.delivery());assert.equal(result.outcome,'succeeded');
 assert.equal(captured.stderr,'recoverable hook diagnostic [REDACTED]');assert.equal(JSON.parse(captured.text).disposition,'reply');
 const log=fs.readFileSync(result.outputLocation,'utf8');assert.match(log,/\[REDACTED\]/);assert(!log.includes('SENTINEL_SECRET'));
});
test('SEC04/05 reconcile supervises jobs separately and reports launch errors',async t=>{const f=fixture(t);f.j.context={companyJob:{timeoutSeconds:14400}};f.j.contentDigest=contentDigest(f.j);await f.r.reconcile();assert.equal(f.executed(),0);assert(f.units.some(a=>a.join(' ')==='start --no-block hq-company-job-job_abc.service'));const unit=fs.readFileSync(path.join(f.c.unitDir,'hq-company-job-job_abc.service'),'utf8');const callSeconds=(MACHINE_TOKEN_BUDGET_MS+COMPANY_API_BUDGET_MS)/1000;
assert.match(unit,new RegExp(`TimeoutStartSec=${14400*2+4*callSeconds+30}`));assert.match(unit,/User=root/);assert.match(unit,/Environment=HQ_RUNNER_UNIT=%n/);assert.match(unit,/KillMode=control-group/);assert.doesNotMatch(unit,/NoNewPrivileges/);assert.equal(serviceTimeoutSeconds(14400,0),14400*2+3*callSeconds+30);assert.equal(serviceTimeoutSeconds(600,3),600*2+6*callSeconds+30);f.r.systemctl=args=>{if(args[0]==='start')throw new Error('launch failed');};await assert.rejects(()=>f.r.reconcile(),/launch failed/);});
test('job launch passes only allowlisted secrets and refuses to run as the runner',async t=>{
  const f=fixture(t);const other=process.getuid()===65534?65533:65534;
  f.c.jobUid=other;f.c.jobGid=other;f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);
  let seen,secretCalls=0;
  f.r.api=async(op,b)=>{assert.equal(op,'secret');assert.deepEqual(b,{secretName:'API_KEY'});secretCalls++;return {value:'SENTINEL_SECRET'};};
  f.r.execute=async(_c,_a,o)=>{seen=o;return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  const ok=await f.r.runDelivery(f.j,f.delivery());
  assert.equal(ok.outcome,'succeeded');assert.equal(seen.uid,other);assert.equal(seen.gid,other);
  assert.equal(seen.env.API_KEY,'SENTINEL_SECRET');
  assert.equal(seen.env.HQ_MACHINE_CREDS_FILE,undefined);assert.equal(seen.env.HQ_MACHINE_TOKEN_STATE_DIR.startsWith(seen.env.HOME+path.sep),true);
  assert.equal(seen.env.HQ_MACHINE_AUTH_REQUIRED,'1');assert.equal(JSON.stringify(seen.env).includes(f.c.stateDir),false);assert.equal(JSON.stringify(seen.env).includes(f.c.machineCredsFile),false);
  f.c.jobUid=process.getuid();f.c.jobGid=process.getgid();let called=false;
  f.r.api=async()=>{throw new Error('secret fetch must not run when the job is not isolated');};
  f.r.execute=async()=>{called=true;return {code:0,text:'{}'};};
  const blocked=await f.r.runDelivery(f.j,f.delivery('run-same-uid','2026-01-05T01:00:00Z'));
  assert.equal(blocked.outcome,'failed');assert.equal(blocked.errorCode,'job_not_isolated');assert.equal(called,false);assert.equal(secretCalls,1);
});
test('optional broker scope adds the job and run only when enabled',async t=>{
  const f=fixture(t);f.c.brokerSecretScope=true;f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);
  f.r.api=async(_op,b)=>{assert.deepEqual(b,{secretName:'API_KEY',jobId:f.j.jobId,runId:'run1'});return {value:'SENTINEL_SECRET'};};
  f.r.execute=async()=>({code:0,text:'{"disposition":"reply","outcome":"complete"}'});
  assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'succeeded');
});
test('a refused privilege drop never starts a process that can read credentials or the ledger',{timeout:20000},async()=>{
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'company-jobs-drop-'));
  try{
    const creds=path.join(dir,'creds'),ledger=path.join(dir,'ledger'),marker=path.join(dir,'marker');
    fs.writeFileSync(creds,'SECRET',{mode:0o600});fs.mkdirSync(ledger,{mode:0o700});fs.writeFileSync(path.join(ledger,'runs.sqlite'),'ledger',{mode:0o600});
    const uid=process.getuid()===65534?65533:65534;
    let dropped=false;
    try{
      const result=await bounded('/bin/bash',['-c','cat "$1" >"$2"; ls "$3" >>"$2"','bash',creds,marker,ledger],{uid,gid:uid,timeout:2000});
      dropped=true;const text=fs.existsSync(marker)?fs.readFileSync(marker,'utf8'):'';
      assert.equal(text.includes('SECRET'),false);assert.notEqual(result.code,0);
    }catch(error){
      assert.equal(dropped,false);assert.equal(error.code,'EPERM');assert.equal(fs.existsSync(marker),false);
    }
    assert.equal(fs.readFileSync(path.join(ledger,'runs.sqlite'),'utf8'),'ledger');
  }finally{fs.rmSync(dir,{recursive:true,force:true});}
});
test('a long-lived unrelated process with a recycled-looking PID survives a job timeout',{timeout:20000},async()=>{
  const unrelated=spawn(process.execPath,['-e','setInterval(()=>{},1000)'],{detached:true,stdio:'ignore'});
  unrelated.unref();
  const born=spawn(process.execPath,['-e','process.exit(0)'],{stdio:'ignore'});
  const recycled=born.pid;
  if (born.exitCode === null && born.signalCode === null) {
    await new Promise(resolve => born.once('exit', resolve));
  }
  const signaled=[];
  const original=process.kill.bind(process);
  process.kill=(target,signal)=>{signaled.push(target);return original(target,signal);};
  const stopped=[];
  try{
    const result=await bounded('/bin/bash',['-c','sleep 30'],{timeout:300,unit:'hq-company-job-run-recycle.service',enterService:false,systemctl:args=>stopped.push(args.slice())});
    assert.equal(result.code,124);
    assert.equal(signaled.includes(unrelated.pid),false);
    assert.equal(signaled.includes(-unrelated.pid),false);
    assert.equal(signaled.includes(recycled),false);
    original(unrelated.pid,0);
    assert.equal(stopped.some(args=>args[0]==='kill'&&args.includes('hq-company-job-run-recycle.service')),true);
    assert.equal(stopped.some(args=>args[0]==='stop'&&args.includes('hq-company-job-run-recycle.service')),true);
    assert.equal(signaled.every(target=>target<0),true);
  }finally{
    process.kill=original;
    try{original(unrelated.pid,'SIGKILL');}catch{/* already dead */}
  }
});
test('numeric weekday and minute ranges render; an unknown weekday is reported per job',async t=>{
  const rendered=calendars({kind:'recurring',cron:'cron(0-30/15 9 * * 2-6 *)',timezone:'UTC'});
  assert.equal(rendered.length,1);assert.match(rendered[0],/^Mon,Tue,Wed,Thu,Fri /);assert.match(rendered[0],/09:00,15,30:00 UTC$/);
  assert.throws(()=>calendars({kind:'recurring',cron:'cron(0 9 * * 8 *)',timezone:'UTC'}),/unsupported_weekday/);
  const f=fixture(t);const bad={...f.j,jobId:'job_bad',schedule:{kind:'recurring',cron:'cron(0 9 * * 8 *)',timezone:'UTC'}};
  bad.contentDigest=contentDigest(bad);
  f.r.api=async(_op,body)=>body.action==='reconcile'?{jobs:[bad,f.j],pending:[],recoverable:[]}:f.delivery();
  const result=await f.r.reconcile();
  assert.equal(result.jobs,1);assert.equal(result.errors,1);assert.deepEqual(result.rejected,[{jobId:'job_bad',code:'unsupported_weekday'}]);
  assert.equal(processStatus('reconcile',result),1);
  assert.equal(processStatus('reconcile',{jobs:1,errors:0}),0);
  assert.equal(processStatus('run',{outcome:'succeeded'}),0);
  assert.equal(processStatus('run',{outcome:'skipped_lock_busy'}),0);
  for (const outcome of ['failed','blocked','timeout','uncertain']) assert.equal(processStatus('run',{outcome}),1);
  assert.equal(['failed','blocked','timeout','uncertain'].includes(result.outcome),false);
  assert.equal(fs.existsSync(path.join(f.c.unitDir,'hq-company-job-job_abc.service')),true);
  assert.equal(fs.existsSync(path.join(f.c.unitDir,'hq-company-job-job_bad.service')),false);
});
test('systemd ExecStart stores a dollar as $$',async t=>{
  const f=fixture(t);f.c.hqRoot='/tmp/company$jobs';await f.r.reconcile();
  const unit=fs.readFileSync(path.join(f.c.unitDir,'hq-company-job-job_abc.service'),'utf8');
  assert.match(unit,/\/tmp\/company\$\$jobs/);assert.equal(unit.includes('/tmp/company$jobs'),false);
});
test('job termination does not poll the process table',()=>{
  const source=fs.readFileSync(new URL('../lib/company-jobs.mjs',import.meta.url),'utf8');
  assert.equal(source.includes("'-ax'"),false);
  assert.equal(source.includes('function descendants'),false);
  assert.equal(source.includes('setInterval('),false);
  assert.equal(source.includes('fs.chmodSync'),false);
  assert.equal(source.includes('fs.chownSync'),false);
  assert.equal(source.includes('--scope'),false);
  assert.equal(source.includes('SetCredential='),false);
  assert.match(source,/workingDirectory: cwd/);
  assert.match(source,/--property=Type=exec/);
  assert.match(source,/secretSourcesReady\(unit\)/);
  assert.match(source,/sweepStaleSecretDirs\(secretRuntimeDirectory\(c\)\)/);
  assert.match(source,/sweepStaleSessionDirs\(prepareSessionRoot\(sessionRuntimeDirectory\(c\)\)\)/);
  assert.equal(source.includes('dropServiceEnvironment'),false);
});
test('a transient service binds the job to the runner cgroup',()=>{
  const wrapped=transientCommand('/bin/bash',['script'],{unit:'hq-company-job-run-run_1.service',user:'hq-jobs',runtimeSec:600,runnerUnit:'hq-company-job-job_abc.service',envFile:'/var/lib/hq-job-runner/state/env-run_1',workingDirectory:'/opt/hq'});
  assert.equal(wrapped.command,'systemd-run');
  assert.equal(wrapped.args.includes('--property=KillMode=control-group'),true);
  assert.equal(wrapped.args.includes('--property=SendSIGKILL=yes'),true);
  assert.equal(wrapped.args.includes('--unit=hq-company-job-run-run_1.service'),true);
  assert.equal(wrapped.args.includes('--property=Type=exec'),true);
  assert.ok(wrapped.args.indexOf('--property=Type=exec')<wrapped.args.indexOf('--'));
  assert.equal(wrapped.args.includes('--property=User=hq-jobs'),true);
  assert.equal(wrapped.args.includes('--property=RuntimeMaxSec=600'),true);
  assert.equal(wrapped.args.includes('--property=PartOf=hq-company-job-job_abc.service'),true);
  assert.equal(wrapped.args.includes('--property=BindsTo=hq-company-job-job_abc.service'),true);
  assert.equal(wrapped.args.includes('--property=EnvironmentFile=/var/lib/hq-job-runner/state/env-run_1'),true);
  assert.equal(wrapped.args.includes('--working-directory=/opt/hq'),true);
  assert.ok(wrapped.args.indexOf('--working-directory=/opt/hq')<wrapped.args.indexOf('--'));
  assert.equal(wrapped.args.includes('--scope'),false);
  assert.equal(wrapped.args.some(arg=>arg.includes('SetCredential=')),false);
  assert.equal(wrapped.args.at(-1),'script');
  const spaced=transientCommand('/bin/bash',['script'],{unit:'hq-company-job-run-run_1.service',user:'hq-jobs',runtimeSec:600,runnerUnit:'hq-company-job-job_abc.service',workingDirectory:'/opt/hq root'});
  assert.equal(spaced.args.includes('--working-directory=/opt/hq root'),true);
});
test('a fresh company job lock blocks overlap and a stale lock is reclaimed',t=>{
  const f=fixture(t);
  const held=f.r.ledger.acquireRunLock({runId:'run1',ttlMs:1000,now:5000});
  assert.ok(held);
  assert.equal(f.r.ledger.acquireRunLock({runId:'run2',ttlMs:1000,now:5999}),null);
  const reclaimed=f.r.ledger.acquireRunLock({runId:'run2',ttlMs:1000,now:6000,unitsActive:false});
  assert.ok(reclaimed);
  assert.equal(f.r.ledger.acquireRunLock({runId:'run3',ttlMs:1000,now:999999,unitsActive:true}),null);
  assert.notEqual(reclaimed.token,held.token);
  assert.equal(f.r.ledger.releaseRunLock(held),false);
  assert.equal(f.r.ledger.releaseRunLock(reclaimed),true);
  assert.equal(runLockTtlMs({}),21600000);
  assert.equal(runLockTtlMs({},{HQ_COMPANY_JOBS_LOCK_TTL_SECONDS:'90'}),90000);
});
test('two company jobs never execute at the same time',async t=>{
  const f=fixture(t);
  f.c.lockPollMs=30;
  f.r.unitsActive=()=>false;// never ask the host's systemd: a live job unit on a Linux test host would hold this test forever
  let entered=0;
  let release;
  const gate=new Promise(resolve=>{release=resolve;});
  let notifyEntered,notifyWaiting,resumeWaiter;
  const started=new Promise(resolve=>{notifyEntered=resolve;});
  const waiting=new Promise(resolve=>{notifyWaiting=resolve;});
  const retry=new Promise(resolve=>{resumeWaiter=resolve;});
  f.r.sleepFn=()=>{notifyWaiting();return retry;};
  f.r.execute=async()=>{entered+=1;notifyEntered();await gate;return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  const first=f.r.runDelivery(f.j,f.delivery('run-lock-1','2026-01-02T01:00:00Z'));
  await started;
  assert.equal(entered,1);
  const second=f.r.runDelivery({...f.j,jobId:'job_def'},{...f.delivery('run-lock-2','2026-01-03T01:00:00Z'),jobId:'job_def'});
  await waiting;
  assert.equal(entered,1);
  release();
  await first;
  resumeWaiter();
  await Promise.all([first,second]);
  assert.equal(entered,2);
});
test('losing the run lock is recorded and not swallowed',async t=>{
  const f=fixture(t);
  f.r.execute=async()=>{f.r.ledger.db.prepare('UPDATE run_lock SET token=?').run('stolen');return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  await assert.rejects(()=>f.r.runDelivery(f.j,f.delivery()),/run_lock_lost/);
  const receipt=JSON.parse(f.r.ledger.db.prepare('SELECT receipt FROM runs').get().receipt);
  assert.equal(receipt.lockRelease,'lost');
  assert.equal(receipt.outcome,'succeeded');
});
test('a later run cannot read the previous run transcript',async t=>{
  const f=fixture(t);
  f.c.jobHome=path.join(f.dir,'jobhome');
  fs.mkdirSync(f.c.jobHome,{mode:0o700});
  const homes=[];
  f.r.execute=async(_command,_args,options)=>{
    homes.push(options.env.HOME);
    fs.writeFileSync(path.join(options.env.HOME,'transcript'),'SENTINEL_SECRET');
    return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};
  };
  await f.r.runDelivery(f.j,f.delivery('run-home-1','2026-01-02T01:00:00Z'));
  assert.equal(fs.existsSync(homes[0]),false);
  await f.r.runDelivery(f.j,f.delivery('run-home-2','2026-01-03T01:00:00Z'));
  assert.notEqual(homes[0],homes[1]);
  assert.equal(fs.existsSync(homes[1]),false);
  const texts=[];
  const walk=dir=>{for(const name of fs.readdirSync(dir)){const full=path.join(dir,name);if(fs.statSync(full).isDirectory())walk(full);else texts.push(fs.readFileSync(full,'utf8'));}};
  walk(f.c.jobHome);
  assert.equal(texts.some(text=>text.includes('SENTINEL_SECRET')),false);
});
test('a hung machine-token refresh is rejected inside its budget',async()=>{
  const started=Date.now();
  await assert.rejects(refreshMachineTokens({getValidMachineTokens:()=>new Promise(()=>{})},{region:'r',clientId:'c'},300),/machine_token_timeout/);
  const elapsed=Date.now()-started;
  assert.ok(elapsed>=250&&elapsed<2000,String(elapsed));
  const source=fs.readFileSync(new URL('../lib/company-jobs.mjs',import.meta.url),'utf8');
  assert.match(source,/refreshMachineTokens\(cloud, creds\)/);
  assert.match(source,/budgetMs = MACHINE_TOKEN_BUDGET_MS/);
  assert.equal(serviceTimeoutSeconds(14400,0),14400*2+3*((MACHINE_TOKEN_BUDGET_MS+COMPANY_API_BUDGET_MS)/1000)+30);
});
test('an ec2-user owned core/scripts/lib is refused',()=>{
  const {assertReleasedCode}=require('../lib/released-code-owner.cjs');
  const ec2User=1000;
  const node=(uid,mode,symlink=false)=>({uid,mode,isSymbolicLink:()=>symlink});
  const entries=new Map([
    ['/',node(0,0o755)],
    ['/opt',node(0,0o755)],
    ['/opt/hq',node(0,0o755)],
    ['/opt/hq/core',node(0,0o755)],
    ['/opt/hq/core/scripts',node(0,0o755)],
    ['/opt/hq/core/scripts/lib',node(ec2User,0o755)],
    ['/opt/hq/core/scripts/lib/company-jobs.mjs',node(0,0o644)],
    ['/opt/company-cloud.mjs',node(0,0o644)],
    ['/usr',node(0,0o755)],
    ['/usr/bin',node(0,0o755)],
    ['/usr/bin/node',node(0,0o755)],
  ]);
  const lstat=target=>{const stat=entries.get(target);if(!stat)throw Object.assign(new Error('missing '+target),{code:'ENOENT'});return stat;};
  const paths=['/opt/hq','/opt/hq/core','/opt/hq/core/scripts','/opt/hq/core/scripts/lib','/opt/hq/core/scripts/lib/company-jobs.mjs','/opt/company-cloud.mjs','/usr/bin/node'];
  assert.throws(()=>assertReleasedCode(paths,lstat),/Released code must be root owned/);
  entries.set('/opt/hq/core/scripts/lib',node(0,0o755));
  assert.doesNotThrow(()=>assertReleasedCode(paths,lstat));
  entries.set('/opt/hq/core/scripts/lib/company-jobs.mjs',node(ec2User,0o644));
  assert.throws(()=>assertReleasedCode(paths,lstat),/Released code must be root owned/);
  entries.set('/opt/hq/core/scripts/lib/company-jobs.mjs',node(0,0o644));
  entries.set('/usr/bin',node(0,0o777));
  assert.throws(()=>assertReleasedCode(paths,lstat),/Released code must be root owned/);
  entries.set('/usr/bin',node(0,0o755));
  entries.set('/opt/hq/core/scripts/lib',node(0,0o755,true));
  assert.throws(()=>assertReleasedCode(paths,lstat),/Symlink refused/);
  const installer=fs.readFileSync(new URL('../company-jobs-install.sh',import.meta.url),'utf8');
  const helper=fs.readFileSync(new URL('../lib/released-code-owner.cjs',import.meta.url),'utf8');
  assert.equal(helper.includes('function assertReleasedCode'),true);
  assert.equal(installer.includes("require(process.argv[2]+'/core/scripts/lib/released-code-owner.cjs')"),true);
  assert.equal(installer.includes("root+'/core/scripts/lib/company-jobs.mjs'"),true);
  assert.equal(installer.includes("root+'/core/scripts/hq-agent-session.sh'"),true);
  // US-052: the company runner never ran the personal reconcile script, and
  // the release no longer ships it, so the installer must not require it.
  assert.equal(installer.includes('outpost-jobs-reconcile.sh'),false);
  assert.equal(installer.includes("root+'/core/scripts/company-job-with-credentials.sh'"),true);
  assert.match(installer,/config\.secretRuntimeDir = '\/run\/hq-company-jobs'/);
  assert.equal(installer.includes('fs.realpathSync(nodeBinary)'),true);
  assert.match(installer,/install -d -m 755 -o root -g root \/var\/lib\/hq-company-jobs \/var\/lib\/hq-company-jobs\/runs/);
  assert.match(installer,/install -d -m 700 -o hq-jobs -g hq-jobs "\$PROJECTS"/);
});
test('a symlink where the run home or its parent would be is refused and the outside target is unchanged',async t=>{
  const f=fixture(t);
  const outside=path.join(f.dir,'outside');
  fs.mkdirSync(outside,{mode:0o755});
  const sentinel=path.join(outside,'keep');
  fs.writeFileSync(sentinel,'preserve',{mode:0o644});
  const before=fs.lstatSync(sentinel);
  f.c.jobHome=path.join(f.dir,'jobhome');
  fs.mkdirSync(f.c.jobHome,{mode:0o755});
  fs.symlinkSync(outside,path.join(f.c.jobHome,'runs'));
  assert.throws(()=>f.r.prepareRunHome('run1',{uid:1,gid:1,user:'hq-jobs'}),/run_home_symlink/);
  assert.equal(fs.readFileSync(sentinel,'utf8'),'preserve');
  assert.equal(fs.lstatSync(sentinel).ino,before.ino);
  assert.equal(fs.lstatSync(sentinel).mode,before.mode);
  assert.deepEqual(fs.readdirSync(outside),['keep']);
  fs.unlinkSync(path.join(f.c.jobHome,'runs'));
  fs.mkdirSync(path.join(f.c.jobHome,'runs'),{mode:0o755});
  fs.symlinkSync(sentinel,path.join(f.c.jobHome,'runs','run-link'));
  const refused=await f.r.runDelivery(f.j,f.delivery('run-link','2026-01-02T01:00:00Z'));
  assert.equal(refused.outcome,'failed');
  assert.equal(refused.errorCode,'run_home_symlink');
  assert.equal(f.executed(),0);
  assert.equal(fs.readFileSync(sentinel,'utf8'),'preserve');
  assert.equal(fs.lstatSync(sentinel).ino,before.ino);
  assert.equal(fs.lstatSync(path.join(f.c.jobHome,'runs','run-link')).isSymbolicLink(),true);
});
// Indigo "main", 2026-12-08: every company job ended session_blocked, "hq-hook
// binary not found". A run's HOME is a new empty folder, HQ's hooks look for
// the engine under that HOME, and nothing put one there.
// A box as the installer leaves it: hq-cli with hq-cloud and the engine package
// inside it, and an HQ root whose Claude hooks call the engine from $HOME.
function hookEngineBox(f,{engine=true,hooks=true,mode=0o755}={}){
  const cli=path.join(f.dir,'npm/lib/node_modules/@indigoai-us/hq-cli');
  const cloud=path.join(cli,'node_modules/@indigoai-us/hq-cloud');
  fs.mkdirSync(cloud,{recursive:true});
  fs.writeFileSync(path.join(cloud,'package.json'),JSON.stringify({name:'@indigoai-us/hq-cloud',version:'1.0.0',main:'index.js'}));
  fs.writeFileSync(path.join(cloud,'index.js'),'');
  f.c.cloudModule=path.join(cloud,'index.js');
  const pkg=path.join(cli,`node_modules/@indigoai-us/hq-hook-${process.platform}-${process.arch}`),binary=path.join(pkg,'bin/hq-hook');
  if(engine){
    fs.mkdirSync(path.join(pkg,'bin'),{recursive:true});
    fs.writeFileSync(path.join(pkg,'package.json'),JSON.stringify({name:path.basename(pkg),version:'5.400.0'}));
    fs.writeFileSync(binary,'#!/bin/sh\necho engine-ran\n');
    for(const target of [pkg,path.join(pkg,'bin'),binary])fs.chmodSync(target,0o755);
    fs.chmodSync(binary,mode);
  }
  // As npm leaves a root install, whatever umask the test runs under: no folder above the engine is group or other writable.
  for(let above=path.dirname(pkg);above!==path.dirname(f.dir);above=path.dirname(above))fs.chmodSync(above,0o755);
  fs.mkdirSync(path.join(f.c.hqRoot,'.claude'),{recursive:true});
  const command=hooks?'sh -c \'h="$HOME/.hq/bin/hq-hook/stable/hq-hook"; [ -x "$h" ] || exit 2; exec "$h" run\'':'bash core/hooks/pre-tool-use.sh';
  fs.writeFileSync(path.join(f.c.hqRoot,'.claude/settings.json'),JSON.stringify({hooks:{PreToolUse:[{hooks:[{type:'command',command}]}]}}));
  return {binary:engine?fs.realpathSync(binary):binary,homes:path.join(f.c.hqRoot,'job-homes')};
}
test('a job run finds the hq-hook engine in its own HOME: one link to the engine hq-cli ships, gone with the run',async t=>{
  const f=fixture(t),box=hookEngineBox(f);
  let seen;
  f.r.execute=async(_c,_a,o)=>{
    const home=o.env.HOME,engine=path.join(home,'.hq/bin/hq-hook/stable/hq-hook');
    // The path the hooks run, from the run's HOME, as the session sees it.
    const ran=spawnSync(engine,[],{encoding:'utf8'});
    seen={home,real:fs.realpathSync(engine),stable:fs.readlinkSync(path.join(home,'.hq/bin/hq-hook/stable')),link:fs.readlinkSync(path.join(home,'.hq/bin/hq-hook/5.400.0/hq-hook')),ran:ran.stdout,
      entries:fs.readdirSync(path.join(home,'.hq/bin/hq-hook')).sort(),modes:['.hq','.hq/bin','.hq/bin/hq-hook','.hq/bin/hq-hook/5.400.0'].map(p=>fs.lstatSync(path.join(home,p)).mode&0o777)};
    return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};
  };
  const receipt=await f.r.runDelivery(f.j,f.delivery('run-engine','2026-01-07T01:00:00Z'));
  assert.equal(receipt.outcome,'succeeded');
  assert.equal(seen.home,path.join(box.homes,'run-engine'));
  // The box's one engine, not a copy; laid out as hq reindex lays it out in a user's home.
  assert.equal(seen.real,box.binary);
  assert.equal(seen.link,box.binary);
  assert.equal(seen.stable,'5.400.0');
  assert.deepEqual(seen.entries,['5.400.0','stable']);
  assert.deepEqual(seen.modes,[0o700,0o700,0o700,0o700]);
  assert.equal(seen.ran,'engine-ran\n');
  // The run home goes when the run ends; the engine stays.
  assert.equal(fs.existsSync(seen.home),false);
  assert.equal(fs.readFileSync(box.binary,'utf8'),'#!/bin/sh\necho engine-ran\n');
});
test('no engine on the box: the run is blocked before any job code, with the reason, and leaves no run home',async t=>{
  const f=fixture(t),box=hookEngineBox(f,{engine:false});
  const receipt=await f.r.runDelivery(f.j,f.delivery('run-none','2026-01-07T01:00:00Z'));
  assert.equal(receipt.outcome,'blocked');
  assert.equal(receipt.errorCode,'hook_engine_missing');
  assert.match(receipt.reason,/^The job was not started: the hq-cli installed on this Outpost has no @indigoai-us\/hq-hook-[a-z0-9]+-[a-z0-9]+ package\. /);
  assert.match(receipt.reason,/hq outposts refresh-config/);
  assert.equal(f.executed(),0);
  assert.equal(fs.existsSync(path.join(box.homes,'run-none')),false);
  // The report to the company carries the same code and reason.
  const reported=f.calls.find(call=>call.action==='report'&&call.runId==='run-none');
  assert.equal(reported.outcome,'blocked');
  assert.equal(reported.errorCode,'hook_engine_missing');
  assert.equal(reported.reason,receipt.reason);
  // Nothing of the job ran, so once the box has its engine the same delivery runs; it is not used up.
  hookEngineBox(f);
  assert.equal((await f.r.runDelivery(f.j,f.delivery('run-none','2026-01-07T01:00:00Z'))).outcome,'succeeded');
  assert.equal(f.executed(),1);
  assert.equal((await f.r.runDelivery(f.j,f.delivery('run-none','2026-01-07T01:00:00Z'))).outcome,'duplicate');
});
test('an engine others can write, or the job account cannot run, is refused; so are settings that cannot be read',async t=>{
  for(const [mode,why] of [[0o775,/not a root-owned install that only root can change/],[0o757,/not a root-owned install that only root can change/],[0o750,/cannot be read and run by the job account/],[0o644,/cannot be read and run by the job account/]]){
    const f=fixture(t);hookEngineBox(f,{mode});
    assert.throws(()=>resolveHookEngine(f.c),error=>error instanceof Refusal&&error.code==='hook_engine_missing'&&why.test(error.reason),`mode ${mode.toString(8)}`);
    const receipt=await f.r.runDelivery(f.j,f.delivery('run-mode','2026-01-07T01:00:00Z'));
    assert.equal(receipt.outcome,'blocked',`mode ${mode.toString(8)}`);
    assert.equal(receipt.errorCode,'hook_engine_missing');
    assert.equal(f.executed(),0);
  }
  // A link where the engine should be is not the package hq-cli ships.
  const linked=fixture(t),box=hookEngineBox(linked);
  fs.renameSync(box.binary,`${box.binary}.real`);fs.symlinkSync(`${box.binary}.real`,box.binary);
  assert.throws(()=>resolveHookEngine(linked.c),error=>error.code==='hook_engine_missing'&&/has no bin\/hq-hook/.test(error.reason));
  // A folder above the engine that anyone can write lets the package be swapped after the check.
  const open=fixture(t),openBox=hookEngineBox(open),scope=path.dirname(path.dirname(path.dirname(openBox.binary)));
  fs.chmodSync(scope,0o777);
  assert.throws(()=>resolveHookEngine(open.c),error=>error.code==='hook_engine_missing'&&/sits in a folder that an account other than root can change/.test(error.reason));
  // Sticky, as /tmp is: only an entry's owner can rename it there.
  fs.chmodSync(scope,0o1777);
  assert.equal(resolveHookEngine(open.c).binary,openBox.binary);
  fs.chmodSync(scope,0o755);
  // A root runner also refuses a folder the job account cannot enter. Only root owns files a root runner
  // accepts, so this branch can be reached only when the test itself runs as root.
  if(process.getuid()===0){
    fs.chmodSync(scope,0o750);
    assert.throws(()=>resolveHookEngine(open.c),error=>error.code==='hook_engine_missing'&&/sits in a folder the job account cannot enter/.test(error.reason));
    fs.chmodSync(scope,0o755);
  }
  // A version that is not a version never becomes a folder name.
  const odd=fixture(t),oddBox=hookEngineBox(odd);
  fs.writeFileSync(path.join(path.dirname(path.dirname(oddBox.binary)),'package.json'),JSON.stringify({version:'../../x'}));
  assert.throws(()=>resolveHookEngine(odd.c),error=>error.code==='hook_engine_missing'&&/no readable version/.test(error.reason));
  // Settings that exist and cannot be read as a file: not proof the hooks do not call the engine.
  const unreadable=fixture(t);hookEngineBox(unreadable);
  fs.rmSync(path.join(unreadable.c.hqRoot,'.claude/settings.json'));fs.mkdirSync(path.join(unreadable.c.hqRoot,'.claude/settings.json'));
  assert.throws(()=>hookEngineRequired(unreadable.c.hqRoot),error=>error.code==='hook_engine_missing'&&/could not be read \(EISDIR\)/.test(error.reason));
  assert.equal((await unreadable.r.runDelivery(unreadable.j,unreadable.delivery('run-dir','2026-01-07T01:00:00Z'))).errorCode,'hook_engine_missing');
});
test('an HQ root whose hooks do not call the engine runs as before, with nothing added to the run home',async t=>{
  for(const setup of ['other-hooks','no-settings']){
    const f=fixture(t);
    if(setup==='other-hooks')hookEngineBox(f,{engine:false,hooks:false});
    assert.equal(hookEngineRequired(f.c.hqRoot),false,setup);
    let engineDir;
    f.r.execute=async(_c,_a,o)=>{engineDir=fs.existsSync(path.join(o.env.HOME,'.hq/bin'));return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
    assert.equal((await f.r.runDelivery(f.j,f.delivery('run-plain','2026-01-07T01:00:00Z'))).outcome,'succeeded',setup);
    assert.equal(engineDir,false,setup);
  }
});
test('a run home that could not get its engine is removed, so the same run can be prepared again',t=>{
  const f=fixture(t),box=hookEngineBox(f),engine=resolveHookEngine(f.c);
  assert.deepEqual(engine,{name:`@indigoai-us/hq-hook-${process.platform}-${process.arch}`,version:'5.400.0',binary:box.binary});
  // The version folder cannot be made: the folder it would sit in does not exist.
  assert.throws(()=>f.r.prepareRunHome('run-half',null,{...engine,version:'missing/5.400.0'}));
  assert.equal(fs.existsSync(path.join(box.homes,'run-half')),false);
  const made=f.r.prepareRunHome('run-half',null,engine);
  assert.equal(fs.realpathSync(path.join(made.runHome,'.hq/bin/hq-hook/stable/hq-hook')),box.binary);
});
test('cleanup removes a run-home symlink entry and leaves its outside target',async t=>{
  const f=fixture(t);
  const sentinel=path.join(f.dir,'root-owned-target');
  fs.writeFileSync(sentinel,'preserve-root',{mode:0o444});
  const before=fs.lstatSync(sentinel);
  f.c.jobHome=path.join(f.dir,'jobhome');
  fs.mkdirSync(f.c.jobHome,{mode:0o755});
  let home;
  let goneBeforeRelease=false;
  const release=f.r.ledger.releaseRunLock.bind(f.r.ledger);
  f.r.ledger.releaseRunLock=lock=>{goneBeforeRelease=Boolean(home)&&!fs.existsSync(home);return release(lock);};
  f.r.execute=async(_command,_args,options)=>{
    home=options.env.HOME;
    fs.symlinkSync(sentinel,path.join(home,'planted'));
    return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};
  };
  const result=await f.r.runDelivery(f.j,f.delivery('run-clean','2026-01-02T01:00:00Z'));
  assert.equal(result.outcome,'succeeded');
  assert.equal(goneBeforeRelease,true);
  assert.equal(fs.existsSync(home),false);
  assert.equal(fs.readFileSync(sentinel,'utf8'),'preserve-root');
  assert.equal(fs.lstatSync(sentinel).ino,before.ino);
  const source=fs.readFileSync(new URL('../lib/company-jobs.mjs',import.meta.url),'utf8');
  const body=source.slice(source.indexOf('async runDelivery'),source.indexOf('function lstatOrNull'));
  const fin=body.slice(body.indexOf('if(session)session.stop()'));
  assert.ok(fin.indexOf('removeRunHome(')>=0&&fin.indexOf('removeRunHome(')<fin.indexOf('release()'));
  assert.match(source,/runuser/);
  assert.match(source,/fs\.rmdirSync\(target\)/);
});
test('an active job-run unit blocks lock reclaim and the service stops with the runner',async t=>{
  const f=fixture(t);
  f.r.unitsActive=()=>true;
  f.c.lockWaitMs=20;
  f.c.lockPollMs=10;
  const held=f.r.ledger.acquireRunLock({runId:'live',ttlMs:1000,now:1000,unitsActive:false});
  f.r.clock=()=>999999;
  assert.equal(await f.r.waitForRunLock('next',1),null);
  f.r.unitsActive=()=>false;
  const took=await f.r.waitForRunLock('next',1);
  assert.ok(took);
  assert.equal(took.reclaimed,true);
  assert.equal(f.r.ledger.releaseRunLock(held),false);
  assert.equal(f.r.ledger.releaseRunLock(took),true);
  assert.equal(jobRunUnitsActive(()=>({error:{code:'ENOENT'}})),false);
  assert.equal(jobRunUnitsActive(()=>({status:1,stdout:''})),true);
  assert.equal(jobRunUnitsActive(()=>({status:0,stdout:''})),false);
  assert.equal(jobRunUnitsActive(()=>({status:0,stdout:'hq-company-job-run-abc.service loaded active running\n'})),true);
  let seen;
  f.r.execute=async(_c,_a,o)=>{seen=o;return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  assert.equal((await f.r.runDelivery(f.j,f.delivery('run-svc','2026-01-06T01:00:00Z'))).outcome,'succeeded');
  assert.equal(seen.enterService,true);
  assert.equal(seen.unit,'hq-company-job-run-run-svc.service');
  assert.equal(seen.runnerUnit,'hq-company-job-job_abc.service');
  assert.equal(seen.serviceUser,'hq-jobs');
  assert.equal(seen.cwd,f.c.hqRoot);
  assert.equal(seen.envFileDir,'/run/hq-company-jobs');
  assert.notEqual(path.resolve(seen.envFileDir),path.resolve(f.c.stateDir));
  assert.deepEqual(seen.secretNames,[]);
});
test('lock wait does not shrink the job budget and a busy lock stays recoverable',async t=>{
  const f=fixture(t);
  f.r.unitsActive=()=>false;
  f.j.context={companyJob:{timeoutSeconds:10}};
  f.j.contentDigest=contentDigest(f.j);
  let now=1000000;
  f.r.clock=()=>now;
  f.c.lockPollMs=5;
  f.c.lockWaitMs=20000;
  let attempts=0;
  const orig=f.r.ledger.acquireRunLock.bind(f.r.ledger);
  f.r.ledger.acquireRunLock=opts=>{attempts+=1;if(attempts===1){now+=4000;return null;}return orig(opts);};
  let seen;
  f.r.execute=async(_c,_a,o)=>{seen=o.timeout;return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  const ran=await f.r.runDelivery(f.j,f.delivery('run-budget','2026-01-02T01:00:00Z'));
  assert.equal(ran.outcome,'succeeded');
  assert.equal(seen,10000);
  assert.ok(attempts>=2);
  f.r.ledger.acquireRunLock=orig;
  const held=f.r.ledger.acquireRunLock({runId:'holder',ttlMs:600000,now,unitsActive:false});
  f.c.lockWaitMs=30;
  f.c.lockPollMs=10;
  const skipped=await f.r.runDelivery(f.j,f.delivery('run-busy','2026-01-03T01:00:00Z'));
  assert.equal(skipped.outcome,'skipped_lock_busy');
  assert.equal(f.r.ledger.completed('run-busy'),false);
  assert.equal(f.r.ledger.db.prepare('SELECT state FROM runs WHERE run_id=?').get('run-busy'),undefined);
  const receipt=path.join(f.c.stateDir,crypto.createHash('sha256').update('run-busy').digest('hex')+'.json');
  assert.equal(JSON.parse(fs.readFileSync(receipt,'utf8')).outcome,'skipped_lock_busy');
  assert.equal(f.r.ledger.releaseRunLock(held),true);
  const recovered=await f.r.runDelivery(f.j,f.delivery('run-busy','2026-01-03T01:00:00Z'));
  assert.equal(recovered.outcome,'succeeded');
});
test('service secrets are written to a mode 0600 env file and never placed on argv',t=>{
  const f=fixture(t);
  const file=writeServiceEnvironment(f.c.stateDir,'run1',{API_KEY:'SENTINEL_SECRET',PATH:'/usr/bin'});
  assert.equal(fs.statSync(file).mode&0o777,0o600);
  assert.match(fs.readFileSync(file,'utf8'),/API_KEY="SENTINEL_SECRET"/);
  const wrapped=transientCommand('/bin/bash',['script'],{unit:'hq-company-job-run-run1.service',user:'hq-jobs',runtimeSec:10,runnerUnit:'hq-company-job-job_abc.service',envFile:file});
  assert.equal(wrapped.args.some(arg=>arg.includes('SENTINEL_SECRET')),false);
  assert.equal(wrapped.args.some(arg=>arg.includes('SetCredential=')),false);
  fs.unlinkSync(file);
  assert.equal(fs.existsSync(file),false);
  assert.throws(()=>writeServiceEnvironment(f.c.stateDir,'run1',{API_KEY:'line\nTWO'}));
});
test('a dead runner lock is reclaimed while its ttl remains and a live job-run unit still blocks',t=>{
  const f=fixture(t);
  const held=f.r.ledger.acquireRunLock({runId:'run1',ttlMs:21600000,now:5000,runnerUnit:'hq-company-job-job_abc.service',holderAlive:true});
  assert.ok(held);
  assert.equal(f.r.ledger.db.prepare('SELECT runner_unit FROM run_lock WHERE id=1').get().runner_unit,'hq-company-job-job_abc.service');
  assert.equal(f.r.ledger.acquireRunLock({runId:'run2',ttlMs:21600000,now:6000,holderAlive:true}),null);
  const reclaimed=f.r.ledger.acquireRunLock({runId:'run2',ttlMs:21600000,now:6000,holderAlive:false,unitsActive:false});
  assert.ok(reclaimed);
  assert.equal(reclaimed.reclaimed,true);
  assert.equal(f.r.ledger.acquireRunLock({runId:'run3',ttlMs:1000,now:999999,unitsActive:true,holderAlive:false}),null);
  assert.equal(f.r.ledger.releaseRunLock(held),false);
  assert.equal(runnerUnitAlive(null,()=>({status:0,stdout:'inactive\n'})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'inactive\n'})),false);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'failed\n'})),false);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'dead\n'})),false);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'active\n'})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'activating\n'})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({error:{code:'ENOENT'}})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:1,stdout:''})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:''})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'ActiveState=inactive\nLoadState=not-found\n'})),true);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'ActiveState=inactive\nLoadState=loaded\n'})),false);
  assert.equal(runnerUnitAlive('hq-company-job-job_abc.service',()=>({status:0,stdout:'inactive\nnot-found\n'})),true);
  assert.equal(serviceUnitActive('hq-company-job-run-run1.service',()=>({error:{code:'ENOENT'}})),false);
  assert.equal(serviceUnitActive('hq-company-job-run-run1.service',()=>({status:0,stdout:'active\n'})),true);
  assert.equal(serviceUnitActive('hq-company-job-run-run1.service',()=>({status:3,stdout:'activating\n'})),false);
  assert.equal(serviceUnitActive('hq-company-job-run-run1.service',()=>({status:0,stdout:'inactive\n'})),false);
  assert.equal(secretSourcesReady('hq-company-job-run-run1.service',()=>({status:0,stdout:'ActiveState=active\nType=exec\n'})),true);
  assert.equal(secretSourcesReady('hq-company-job-run-run1.service',()=>({status:0,stdout:'ActiveState=active\nType=simple\n'})),false);
  assert.equal(secretSourcesReady('hq-company-job-run-run1.service',()=>({status:0,stdout:'ActiveState=activating\nType=exec\n'})),false);
  assert.equal(secretSourcesReady('hq-company-job-run-run1.service',()=>({error:{code:'ENOENT'}})),false);
});
test('a crashed holder of the same job is reclaimed on the next tick',async t=>{
  const f=fixture(t);
  const now=5000000;
  f.r.clock=()=>now;
  f.r.unitsActive=()=>false;
  f.c.lockWaitMs=40;
  f.c.lockPollMs=10;
  const crashed='run-dead';
  const held=f.r.ledger.acquireRunLock({runId:crashed,ttlMs:21600000,now,runnerUnit:`hq-company-job-run-${crashed}.service`,holderAlive:true});
  assert.equal(f.r.ledger.db.prepare('SELECT runner_unit FROM run_lock').get().runner_unit,`hq-company-job-run-${crashed}.service`);
  const probed=[];
  f.r.runnerAlive=unit=>{probed.push(unit);return unit==='hq-company-job-job_abc.service';};
  const orig=f.r.ledger.acquireRunLock.bind(f.r.ledger);
  let recorded;
  f.r.ledger.acquireRunLock=opts=>{recorded=opts.runnerUnit;return orig(opts);};
  const next=await f.r.runDelivery(f.j,f.delivery('run-next','2026-01-03T01:00:00Z'));
  assert.equal(next.outcome,'succeeded');
  assert.equal(recorded,'hq-company-job-run-run-next.service');
  assert.equal(probed.includes(`hq-company-job-run-${crashed}.service`),true);
  assert.equal(probed.includes('hq-company-job-job_abc.service'),false);
  assert.equal(f.r.ledger.releaseRunLock(held),false);
});
test('a collected per-run unit is reclaimed only after its owner exits',async t=>{
  const f=fixture(t);
  const child=spawn(process.execPath,['-e','process.exit(0)'],{stdio:'ignore'});
  const dead=child.pid;
  await new Promise(resolve=>{child.once('exit',resolve);if(child.exitCode!==null)resolve();});
  const missing={alive:true,missing:true};
  const held=f.r.ledger.acquireRunLock({runId:'run-dead',ttlMs:21600000,now:5000,owner:dead,runnerUnit:'hq-company-job-run-run-dead.service',identityOf:()=>'dead-owner'});
  assert.ok(held);
  const reclaimed=f.r.ledger.acquireRunLock({runId:'run-next',ttlMs:21600000,now:6000,unitProbe:missing});
  assert.ok(reclaimed);
  assert.equal(reclaimed.reclaimed,true);
  assert.equal(f.r.ledger.acquireRunLock({runId:'run-wait',ttlMs:21600000,now:7000,unitProbe:missing}),null);
});
test('the lock unit probe does not hold the sqlite write transaction',t=>{
  const f=fixture(t);
  f.r.ledger.acquireRunLock({runId:'held',ttlMs:1000,now:1000,runnerUnit:'hq-company-job-run-held.service',holderAlive:true});
  let wroteDuringProbe=false;
  const result=f.r.ledger.acquireRunLock({runId:'next',ttlMs:1000,now:1001,unitAlive:()=>{
    const other=new Ledger(f.c.stateDir);
    try{
      other.db.exec('PRAGMA busy_timeout=200');
      other.db.exec('BEGIN IMMEDIATE');
      wroteDuringProbe=true;
      other.db.exec('ROLLBACK');
    }finally{other.close();}
    return false;
  }});
  assert.equal(wroteDuringProbe,true);
  assert.ok(result);
  assert.equal(f.r.ledger.db.prepare('SELECT run_id FROM run_lock WHERE id=1').get().run_id,'next');
});
test('runner start removes stale secret dirs and keeps an active run',t=>{
  const f=fixture(t);
  const runtime=path.join(f.dir,'run');
  fs.mkdirSync(runtime,{mode:0o700});
  const outside=path.join(f.dir,'outside');
  fs.writeFileSync(outside,'preserve');
  const stale=path.join(runtime,'run-stale');
  fs.mkdirSync(stale,{mode:0o700});
  fs.writeFileSync(path.join(stale,'API_KEY'),'SECRET',{mode:0o600});
  fs.symlinkSync(outside,path.join(stale,'planted'));
  const live=path.join(runtime,'run-live');
  fs.mkdirSync(live,{mode:0o700});
  fs.writeFileSync(path.join(live,'API_KEY'),'LIVE',{mode:0o600});
  const pre=path.join(runtime,'run-pre');
  fs.mkdirSync(pre,{mode:0o700});
  fs.writeFileSync(path.join(pre,'API_KEY'),'PRE',{mode:0o600});
  fs.mkdirSync(path.join(runtime,'tokens'),{mode:0o700});
  fs.writeFileSync(path.join(runtime,'tokens','machine'),'token',{mode:0o600});
  fs.symlinkSync(outside,path.join(runtime,'run-link'));
  assert.deepEqual(sweepStaleSecretDirs(runtime,unit=>runnerUnitAlive(unit,()=>({error:{code:'ENOENT'}}))),[]);
  assert.equal(fs.existsSync(stale),true);
  const removed=sweepStaleSecretDirs(runtime,unit=>unit==='hq-company-job-run-run-live.service'||unit==='hq-company-job-run-run-pre-pre.service');
  assert.deepEqual(removed,['run-stale']);
  assert.equal(fs.existsSync(stale),false);
  assert.equal(fs.readFileSync(outside,'utf8'),'preserve');
  assert.equal(fs.readFileSync(path.join(live,'API_KEY'),'utf8'),'LIVE');
  assert.equal(fs.readFileSync(path.join(pre,'API_KEY'),'utf8'),'PRE');
  assert.equal(fs.readFileSync(path.join(runtime,'tokens','machine'),'utf8'),'token');
  assert.equal(fs.lstatSync(path.join(runtime,'run-link')).isSymbolicLink(),true);
});
test('a busy lock does not advance last and the next scheduled run coalesces',async t=>{
  const f=fixture(t);
  f.r.unitsActive=()=>false;
  const first=await f.r.runDelivery(f.j,f.delivery('run-first','2026-01-02T01:00:00Z'));
  assert.equal(first.outcome,'succeeded');
  assert.equal(f.r.ledger.last(f.j.jobId),'2026-01-02T01:00:00Z');
  const held=f.r.ledger.acquireRunLock({runId:'holder',ttlMs:600000,now:Date.now()});
  f.c.lockWaitMs=30;
  f.c.lockPollMs=10;
  const skipped=await f.r.runDelivery(f.j,f.delivery('run-busy','2026-01-03T01:00:00Z'));
  assert.equal(skipped.outcome,'skipped_lock_busy');
  assert.equal(f.r.ledger.last(f.j.jobId),'2026-01-02T01:00:00Z');
  assert.equal(f.r.ledger.completed('run-busy'),false);
  assert.equal(f.r.ledger.db.prepare('SELECT state FROM runs WHERE run_id=?').get('run-busy'),undefined);
  assert.equal(f.r.ledger.releaseRunLock(held),true);
  const later=await f.r.runDelivery(f.j,f.delivery('run-later','2026-01-04T01:00:00Z'));
  assert.equal(later.outcome,'succeeded');
  assert.equal(later.coalesced,true);
});
test('multiline secrets are credential files on the runtime dir and never reach argv',t=>{
  const f=fixture(t);
  const runtime=path.join(f.dir,'runtime');
  fs.mkdirSync(runtime,{mode:0o700});
  const pem='-----BEGIN-----\nline two\n-----END-----\n';
  const material=prepareServiceMaterial(runtime,'run1',{API_KEY:pem,PATH:'/usr/bin',HOME:'/var/lib/hq-company-jobs'},['API_KEY']);
  assert.equal(fs.readFileSync(path.join(material.dir,'API_KEY'),'utf8'),pem);
  assert.equal(fs.readFileSync(material.envFile,'utf8').includes('BEGIN'),false);
  assert.equal(fs.statSync(material.dir).mode&0o777,0o700);
  assert.equal(fs.statSync(path.join(material.dir,'API_KEY')).mode&0o777,0o600);
  const wrapped=transientCommand('/bin/bash',['script'],{unit:'hq-company-job-run-run1.service',user:'hq-jobs',runtimeSec:10,runnerUnit:'hq-company-job-job_abc.service',envFile:material.envFile,workingDirectory:'/opt/hq',credentials:material.credentials,wrapper:'/opt/hq/core/scripts/company-job-with-credentials.sh'});
  const joined=wrapped.args.join('\n');
  assert.equal(joined.includes(pem),false);
  assert.equal(joined.includes('BEGIN'),false);
  assert.equal(wrapped.args.some(arg=>arg.startsWith('--property=LoadCredential=API_KEY:')),true);
  assert.equal(wrapped.args.includes('--working-directory=/opt/hq'),true);
  assert.equal(wrapped.args.some(arg=>arg.includes('SetCredential=')),false);
  assert.ok(wrapped.args.indexOf('--working-directory=/opt/hq')<wrapped.args.indexOf('--'));
  assert.equal(wrapped.args[wrapped.args.indexOf('--')+1],'/opt/hq/core/scripts/company-job-with-credentials.sh');
  fs.rmSync(material.dir,{recursive:true,force:true});
  assert.throws(()=>prepareServiceMaterial(runtime,'run-nul',{API_KEY:'a\0b'},['API_KEY']),/invalid_env_value/);
  assert.equal(secretRuntimeDirectory(f.c),'/run/hq-company-jobs');
  assert.throws(()=>secretRuntimeDirectory({...f.c,secretRuntimeDir:f.c.stateDir}),/secret_runtime_persistent/);
});
test('a symlink secret runtime dir is refused and the outside dir stays empty',t=>{
  const f=fixture(t);
  const outside=path.join(f.dir,'outside-secrets');
  fs.mkdirSync(outside,{mode:0o700});
  const runtime=path.join(f.dir,'runtime');
  fs.mkdirSync(runtime,{mode:0o700});
  fs.symlinkSync(outside,path.join(runtime,'run1'));
  assert.throws(()=>prepareServiceMaterial(runtime,'run1',{API_KEY:'pem\nline'},['API_KEY']),/secret_runtime_symlink/);
  assert.deepEqual(fs.readdirSync(outside),[]);
  assert.equal(fs.lstatSync(path.join(runtime,'run1')).isSymbolicLink(),true);
});
test('credential loader preserves multiline secret bytes',async t=>{
  const f=fixture(t);
  const pem='-----BEGIN-----\nline two\n-----END-----\n';
  const dir=path.join(f.dir,'creds');
  fs.mkdirSync(dir,{mode:0o700});
  fs.writeFileSync(path.join(dir,'names'),'API_KEY\n',{mode:0o600});
  fs.writeFileSync(path.join(dir,'API_KEY'),pem,{mode:0o600});
  const script=new URL('../company-job-with-credentials.sh',import.meta.url);
  const result=await new Promise((resolve,reject)=>{
    const child=spawn('/bin/sh',[script.pathname,process.execPath,'-e','process.stdout.write(process.env.API_KEY ?? "")'],{env:{PATH:process.env.PATH,CREDENTIALS_DIRECTORY:dir}});
    let out='',err='';
    child.stdout.on('data',chunk=>out+=chunk);
    child.stderr.on('data',chunk=>err+=chunk);
    child.on('error',reject);
    child.on('close',code=>resolve({code,out,err}));
  });
  assert.equal(result.err,'');
  assert.equal(result.code,0);
  assert.equal(result.out,pem);
});
test('secrets stay on disk until the job unit is active and then the directory is removed',async t=>{
  const f=fixture(t);
  const home=path.join(f.dir,'secret-home');
  fs.mkdirSync(home,{mode:0o700});
  fs.writeFileSync(path.join(home,'API_KEY'),'secret',{mode:0o600});
  const pending=await releaseSecretsAfterActive(home,()=>false,{intervalMs:10,budgetMs:40});
  assert.equal(pending,'pending');
  assert.equal(fs.readFileSync(path.join(home,'API_KEY'),'utf8'),'secret');
  let active=false;
  const waiting=releaseSecretsAfterActive(home,()=>active,{intervalMs:10,budgetMs:500});
  await new Promise(resolve=>setTimeout(resolve,30));
  assert.equal(fs.existsSync(path.join(home,'API_KEY')),true);
  active=true;
  assert.equal(await waiting,'released');
  assert.equal(fs.existsSync(home),false);
});

// Mirrors hq-pro-agents src/outpost/company-job-freshness.ts parseCompanyJobReport, the server's report contract.
function serverAcceptsReport(b){
 return b.action==='report'&&/^job_[A-Za-z0-9]+$/.test(b.jobId)&&typeof b.revision==='string'&&b.revision.length>=1&&b.revision.length<=80
  &&/^(?:[a-f0-9-]{36}|[a-f0-9]{64})$/.test(b.runId)&&Number.isFinite(Date.parse(b.scheduledAt))&&Number.isFinite(Date.parse(b.endedAt))
  &&typeof b.outcome==='string'&&/^[a-z0-9_-]{1,64}$/.test(b.outcome)&&(!('exitCode' in b)||Number.isFinite(b.exitCode))&&(!('coalesced' in b)||typeof b.coalesced==='boolean');
}
const RUN_A='a'.repeat(64), RUN_B='b'.repeat(64);
test('reconcile posts a jobs heartbeat on every tick before reconciling',async t=>{const f=fixture(t);await f.r.reconcile();await f.r.reconcile();const beats=f.calls.filter(c=>c.op==='jobs'&&c.action==='heartbeat');assert.equal(beats.length,2);assert.deepEqual(beats[0],{op:'jobs',action:'heartbeat'});const first=f.calls.findIndex(c=>c.action==='heartbeat');assert(first<f.calls.findIndex(c=>c.action==='reconcile'));});
test('heartbeat failure is logged and does not break reconcile',async t=>{const f=fixture(t);const warnings=[];f.r.warn=l=>warnings.push(l);const inner=f.r.api;f.r.api=async(op,b)=>{if(b.action==='heartbeat'){const e=new Error('x');e.status=503;throw e;}return inner(op,b);};const result=await f.r.reconcile();assert.equal(result.jobs,1);assert.equal(warnings.length,1);assert.equal(JSON.parse(warnings[0]).event,'heartbeat_post_failed');assert.equal(JSON.parse(warnings[0]).status,503);});
test('successful run posts a report in the server contract shape',async t=>{const f=fixture(t);const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));assert.equal(receipt.outcome,'succeeded');const reports=f.calls.filter(c=>c.action==='report');assert.equal(reports.length,1);const {op,...body}=reports[0];assert.equal(op,'jobs');assert(serverAcceptsReport(body),JSON.stringify(body));assert.equal(body.scheduledAt,'2026-01-02T01:00:00Z');assert.equal(body.runId,RUN_A);assert.equal(body.revision,'revision1');assert.equal(body.outcome,'succeeded');assert.equal(body.exitCode,0);assert.equal(body.endedAt,receipt.endedAt);});
test('secret_denied run reports outcome blocked with its error code',async t=>{const f=fixture(t);f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);const sent=[];f.r.api=async(op,b)=>{if(op==='secret'){const e=new Error('company_api_403');e.status=403;throw e;}sent.push({op,...b});return {ok:true};};const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_B));assert.equal(receipt.outcome,'blocked');assert.equal(f.executed(),0);assert.equal(sent.length,1);const {op,...body}=sent[0];assert.equal(op,'jobs');assert(serverAcceptsReport(body));assert.equal(body.outcome,'blocked');assert.equal(body.errorCode,'secret_denied');assert.equal(body.scheduledAt,'2026-01-02T01:00:00Z');});
test('failed and timed-out runs post reports with outcome and error code',async t=>{const f=fixture(t);let code=1;f.r.execute=async()=>({code,text:''});assert.equal((await f.r.runDelivery(f.j,f.delivery(RUN_A))).outcome,'failed');code=124;assert.equal((await f.r.runDelivery(f.j,f.delivery(RUN_B,'2026-01-02T17:00:00Z'))).outcome,'timeout');const reports=f.calls.filter(c=>c.action==='report');assert.deepEqual(reports.map(r=>[r.outcome,r.exitCode]),[['failed',1],['timeout',124]]);for(const r of reports){const {op,...b}=r;assert(serverAcceptsReport(b));}});
test('report failure is logged and does not change the receipt',async t=>{const f=fixture(t);const warnings=[];f.r.warn=l=>warnings.push(l);f.r.api=async(op,b)=>{if(b.action==='report')throw new Error('offline');return {};};const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));assert.equal(receipt.outcome,'succeeded');assert.equal(warnings.length,1);const w=JSON.parse(warnings[0]);assert.equal(w.event,'report_post_failed');assert.equal(w.runId,RUN_A);assert.equal(w.outcome,'succeeded');const stored=JSON.parse(fs.readFileSync(fs.readdirSync(f.c.stateDir).filter(n=>n.endsWith('.json')).map(n=>path.join(f.c.stateDir,n))[0],'utf8'));assert.equal(stored.outcome,'succeeded');});
// liveops-09 / feedback 40a4ead4: an exit-0 session that did no work was recorded as succeeded.
test('exit 0 without an outcome is failed with session_outcome_missing and a bounded reason',async t=>{const f=fixture(t);const text='The alert script did not run. hq sync pull failed with "No valid HQ session and interactive login is disabled. Run `hq login` first." '+'x'.repeat(900);f.r.execute=async()=>({code:0,text:JSON.stringify({contractVersion:1,disposition:'reply',text})});const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));assert.equal(receipt.outcome,'failed');assert.equal(receipt.errorCode,'session_outcome_missing');assert.equal(receipt.exitCode,0);assert(receipt.reason.startsWith('The alert script did not run.'));assert(receipt.reason.length<=500);const [report]=f.calls.filter(c=>c.action==='report');const {op,...body}=report;assert(serverAcceptsReport(body));assert.equal(body.outcome,'failed');assert.equal(body.errorCode,'session_outcome_missing');assert.equal(body.reason,receipt.reason);});
test('blocked and needs_input outcomes are failed runs carrying the agent reason',async t=>{const f=fixture(t);let resp={disposition:'reply',text:'Could not run',outcome:'blocked',outcomeReason:'No valid HQ session on the Outpost'};f.r.execute=async()=>({code:0,text:JSON.stringify(resp)});const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));assert.deepEqual([a.outcome,a.errorCode,a.reason],['failed','session_blocked','No valid HQ session on the Outpost']);resp={disposition:'reply',text:'Which channel?',outcome:'needs_input',outcomeReason:'channel not named'};const b=await f.r.runDelivery(f.j,f.delivery(RUN_B,'2026-01-02T17:00:00Z'));assert.deepEqual([b.outcome,b.errorCode,b.reason],['failed','session_needs_input','channel not named']);});
test('only outcome complete is succeeded and it carries no reason',async t=>{const f=fixture(t);f.r.execute=async()=>({code:0,text:JSON.stringify({disposition:'reply',text:'Posted to #alerts',outcome:'complete'})});const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));assert.equal(receipt.outcome,'succeeded');assert.equal(receipt.errorCode,undefined);assert.equal(receipt.reason,undefined);const [report]=f.calls.filter(c=>c.action==='report');assert.equal('reason' in report,false);});
test('no_reply disposition is failed and the reason never carries a granted secret',()=>{assert.deepEqual(classifySessionResponse({disposition:'no_reply'}),{outcome:'failed',errorCode:'session_not_successful',reason:''});const v=classifySessionResponse({disposition:'reply',text:'token SENTINEL_SECRET leaked\nline'},['SENTINEL_SECRET']);assert.equal(v.reason,'token [REDACTED] leaked line');});
test('job prompt asks the agent for the outcome envelope',async t=>{const f=fixture(t);let input;f.r.execute=async(_c,_a,o)=>{input=JSON.parse(o.input);return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};await f.r.runDelivery(f.j,f.delivery(RUN_A));assert(input.messageText.includes(JOB_OUTCOME_INSTRUCTION));assert(input.messageText.indexOf(JOB_OUTCOME_INSTRUCTION)<input.messageText.indexOf('Execution fingerprint:'));});
test('run reason redacts the box sign-in token as well as granted secrets',async t=>{const f=fixture(t);f.r.providerSignIn=async()=>({env:{CLAUDE_CODE_OAUTH_TOKEN:'SIGNIN_TOKEN_VALUE'}});f.r.execute=async()=>({code:0,text:JSON.stringify({disposition:'reply',text:'saw SIGNIN_TOKEN_VALUE and SENTINEL_SECRET',outcome:'blocked',outcomeReason:'saw SIGNIN_TOKEN_VALUE'})});f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);const r=await f.r.runDelivery(f.j,f.delivery(RUN_A));assert.equal(r.outcome,'failed');assert.equal(r.reason,'saw [REDACTED]');});

test('a job signs in as the Outpost through a delegated session file the runner keeps fresh and removes',async t=>{
  const f=fixture(t);f.c.machineSessionRefreshMs=20;
  // The root runner units run under UMask=0077; the session file and its directories must still be group-readable.
  const umask=process.umask(0o077);t.after(()=>process.umask(umask));
  let seen,first,later;
  f.r.execute=async(cmd,args,o)=>{
    seen=o;
    const file=o.env.HQ_MACHINE_SESSION_FILE;
    assert.equal(file,path.join(f.c.sessionRuntimeDir,'run1',MACHINE_SESSION_FILE));
    assert.equal(fs.statSync(file).mode&0o777,0o640);
    assert.equal(fs.statSync(path.dirname(file)).mode&0o777,0o710);
    assert.equal(fs.statSync(f.c.sessionRuntimeDir).mode&0o777,0o711);
    first=JSON.parse(fs.readFileSync(file,'utf8'));
    // The runner rewrites the file with fresh tokens while the job is still running.
    const until=Date.now()+2000;
    while(f.mints.length<2&&Date.now()<until)await new Promise(r=>setTimeout(r,10));
    const deadline=Date.now()+2000;
    do{later=JSON.parse(fs.readFileSync(file,'utf8'));if(later.idToken!==first.idToken)break;await new Promise(r=>setTimeout(r,10));}while(Date.now()<deadline);
    return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};
  };
  const result=await f.r.runDelivery(f.j,f.delivery());
  assert.equal(result.outcome,'succeeded');
  assert.deepEqual({...first,idToken:undefined,accessToken:undefined,issuedAt:undefined,expiresAt:undefined},{version:1,entityType:'company-outpost',entityUid:'out_test',username:'out-test@outposts.example.test',clientId:'client1',region:'us-east-1',idToken:undefined,accessToken:undefined,issuedAt:undefined,expiresAt:undefined});
  assert.equal(first.idToken,f.mints[0].idToken);assert.equal(first.accessToken,f.mints[0].accessToken);
  assert.equal(JSON.stringify(first).includes('MUST_NEVER_LEAVE_RUNNER'),false);
  assert.ok(f.mints.length>=2,'session refreshed while the job ran');
  assert.equal(later.idToken,f.mints[f.mints.length-1].idToken);
  // Contract the hq CLI reads: required machine mode, per-run token state, no credentials file.
  assert.equal(seen.env.HQ_MACHINE_AUTH_REQUIRED,'1');assert.equal(seen.env.HQ_REQUIRE_MACHINE_IDENTITY,'1');
  assert.equal(seen.env.HQ_MACHINE_TOKEN_STATE_DIR,path.join(seen.env.HOME,'.hq/machine-tokens'));
  assert.equal(seen.env.HQ_MACHINE_CREDS_FILE,undefined);
  for(const tokens of f.mints)for(const value of [tokens.idToken,tokens.accessToken]){assert.ok(seen.redactions.includes(value),'token redacted from captured output');assert.equal(JSON.stringify(seen.env).includes(value),false);}
  // The per-run session directory left with the run; nothing persisted holds a token.
  assert.equal(fs.existsSync(seen.env.HQ_MACHINE_SESSION_FILE),false);assert.equal(fs.existsSync(path.dirname(seen.env.HQ_MACHINE_SESSION_FILE)),false);assert.equal(fs.existsSync(seen.env.HOME),false);
  for(const file of fs.readdirSync(f.c.stateDir)){const bytes=fs.readFileSync(path.join(f.c.stateDir,file));assert.equal(bytes.includes(Buffer.from('SYNTHETIC-ID')),false,file);assert.equal(bytes.includes(Buffer.from('SYNTHETIC-ACCESS')),false,file);}
  // A later run starts from a fresh mint; the file is never shared across runs.
  const count=f.mints.length;
  f.r.execute=async(cmd,args,o)=>{const doc=JSON.parse(fs.readFileSync(o.env.HQ_MACHINE_SESSION_FILE,'utf8'));assert.equal(doc.idToken,f.mints[count].idToken);assert.notEqual(o.env.HOME,seen.env.HOME);return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  assert.equal((await f.r.runDelivery(f.j,f.delivery('run2','2026-01-03T01:00:00Z'))).outcome,'succeeded');
});
test('the precondition script runs with the same HQ sign-in as the session',async t=>{
  const f=fixture(t);f.j.script='echo ready';f.j.contentDigest=contentDigest(f.j);
  const launches=[];
  f.r.execute=async(cmd,args,o)=>{launches.push({cmd,args,env:o.env,unit:o.unit});return {code:0,text:args[1]==='echo ready'?'ready\n':'{"disposition":"reply","outcome":"complete"}'};};
  assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'succeeded');
  assert.equal(launches.length,2);assert.match(launches[0].unit,/-pre\.service$/);
  assert.equal(launches[0].env.HQ_MACHINE_SESSION_FILE,launches[1].env.HQ_MACHINE_SESSION_FILE);
  assert.equal(launches[0].env.HQ_MACHINE_AUTH_REQUIRED,'1');assert.equal(f.mints.length,1);
});
test('a job whose machine session cannot be issued is blocked before any job code runs',async t=>{
  const f=fixture(t);
  f.r.machineTokens=async()=>{throw new Error('cognito unreachable');};
  const blocked=await f.r.runDelivery(f.j,f.delivery());
  assert.equal(blocked.outcome,'blocked');assert.equal(blocked.errorCode,'machine_session_unavailable');assert.equal(f.executed(),0);
  assert.match(fs.readFileSync(blocked.outputLocation,'utf8'),/machine_session_unavailable/);
  assert.equal(fs.readFileSync(blocked.outputLocation,'utf8').includes('cognito unreachable'),false);
  const r=new CompanyRunner(f.c,async(op,body)=>body.action==='reconcile'?{jobs:[f.j],pending:[],recoverable:[]}:f.delivery('run-nosource','2026-01-03T01:00:00Z'),{systemctl:()=>{},execute:async()=>{throw new Error('must not run');}});t.after(()=>r.close());
  // A runner wired without a token source is a programming error, reported as failed, and still runs no job code.
  const missing=await r.runDelivery(f.j,f.delivery('run-nosource','2026-01-03T01:00:00Z'));
  assert.equal(missing.outcome,'failed');assert.equal(missing.errorCode,'machine_session_source_required');
});
test('a failed refresh is logged without token text and the job keeps running',async t=>{
  const f=fixture(t);f.c.machineSessionRefreshMs=10;
  const mint=f.r.machineTokens;let calls=0;
  f.r.machineTokens=async()=>{calls++;if(calls>1)throw new Error('cognito unreachable');return mint();};
  f.r.execute=async()=>{const until=Date.now()+1500;while(calls<2&&Date.now()<until)await new Promise(r=>setTimeout(r,10));await new Promise(r=>setTimeout(r,30));return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  const result=await f.r.runDelivery(f.j,f.delivery());
  assert.equal(result.outcome,'succeeded');
  const log=fs.readFileSync(result.outputLocation,'utf8');
  assert.match(log,/"machineSession":"refresh_failed"/);assert.equal(log.includes('cognito unreachable'),false);assert.equal(log.includes('SYNTHETIC-ID'),false);
});
test('the machine session document carries identity bindings and tokens only; existing job env is unchanged',()=>{
  const identity={username:'out-test@outposts.example.test',clientId:'client1',region:'us-east-1',entityType:'company-outpost',entityUid:'out_test',secret:'MUST_NEVER_LEAVE_RUNNER',hostKeyPath:'/etc/hq/key.pem'};
  const tokens={idToken:'ID-TOKEN',accessToken:'ACCESS-TOKEN',refreshToken:'REFRESH-TOKEN',expiresAt:'2026-01-02T02:00:00Z'};
  const document=machineSessionDocument(identity,tokens,5);
  assert.deepEqual(Object.keys(document).sort(),['accessToken','clientId','entityType','entityUid','expiresAt','idToken','issuedAt','region','username','version']);
  assert.equal(document.expiresAt,Date.parse('2026-01-02T02:00:00Z'));assert.equal(document.issuedAt,5);
  assert.equal(JSON.stringify(document).includes('MUST_NEVER_LEAVE_RUNNER'),false);assert.equal(JSON.stringify(document).includes('REFRESH-TOKEN'),false);
  assert.throws(()=>machineSessionDocument({...identity,entityType:'agent',entityUid:'agt_x'},tokens),/machine_session_identity/);
  assert.throws(()=>machineSessionDocument(identity,{...tokens,idToken:''}),/machine_session_tokens/);
  assert.throws(()=>machineSessionDocument(identity,{...tokens,expiresAt:'soon'}),/machine_session_tokens/);
  assert.deepEqual(machineSessionEnvironment('/run/hq-company-jobs-sessions/run1','/var/lib/hq-company-jobs/runs/run1'),{HQ_MACHINE_SESSION_FILE:'/run/hq-company-jobs-sessions/run1/machine-session.json',HQ_MACHINE_TOKEN_STATE_DIR:'/var/lib/hq-company-jobs/runs/run1/.hq/machine-tokens',HQ_MACHINE_AUTH_REQUIRED:'1',HQ_REQUIRE_MACHINE_IDENTITY:'1'});
  assert.equal(sessionRuntimeDirectory({}),'/run/hq-company-jobs-sessions');
  assert.throws(()=>sessionRuntimeDirectory({sessionRuntimeDir:'/var/lib/x',stateDir:'/var/lib/x'}),/session_runtime_persistent/);
  assert.deepEqual(Object.keys(jobEnvironment({hqRoot:'/opt/hq',companyUid:'cmp_test',outpostId:'outpost_cmp_test',attemptId:'a1'},{API_KEY:'v'})).sort(),['API_KEY','HOME','HQ_AGENT_WORKDIR','HQ_COMPANY_OUTPOST_ATTEMPT','HQ_COMPANY_OUTPOST_ID','HQ_COMPANY_UID','HQ_ROOT','LANG','PATH']);
});

test('a session directory swapped for a symlink is refused on refresh and the outside target stays untouched',async t=>{
  const f=fixture(t);f.c.machineSessionRefreshMs=10;
  const outside=path.join(f.dir,'outside');fs.mkdirSync(outside,{mode:0o700});
  f.r.execute=async(cmd,args,o)=>{
    const dir=path.dirname(o.env.HQ_MACHINE_SESSION_FILE);
    fs.rmSync(dir,{recursive:true,force:true});fs.symlinkSync(outside,dir);
    const until=Date.now()+1500;while(f.mints.length<2&&Date.now()<until)await new Promise(r=>setTimeout(r,10));
    await new Promise(r=>setTimeout(r,40));
    return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};
  };
  const result=await f.r.runDelivery(f.j,f.delivery());
  assert.equal(result.outcome,'succeeded');
  assert.deepEqual(fs.readdirSync(outside),[]);
  assert.match(fs.readFileSync(result.outputLocation,'utf8'),/"machineSession":"refresh_failed","code":"session_runtime_symlink"/);
  assert.deepEqual(fs.readdirSync(f.c.sessionRuntimeDir),[]);
});
test('tokens minted after launch are redacted from the session output even with a box sign-in token in play',async t=>{
  const f=fixture(t);f.c.provider='claude';f.c.machineSessionRefreshMs=10;
  f.r.signin={usesBoxSignIn:()=>true,TOKEN_ENV:'CLAUDE_CODE_OAUTH_TOKEN',credentialFile:()=>path.join(f.dir,'unused'),claudeAccessToken:()=>['SYNTHETIC','OAUTH',crypto.randomUUID()].join('-')};
  let seen;
  f.r.execute=async(cmd,args,o)=>{seen=o;const until=Date.now()+1500;while(f.mints.length<2&&Date.now()<until)await new Promise(r=>setTimeout(r,10));await new Promise(r=>setTimeout(r,20));return {code:0,text:'{"disposition":"reply","outcome":"complete"}'};};
  assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'succeeded');
  assert.ok(f.mints.length>=2);
  for(const tokens of f.mints)assert.ok(seen.redactions.includes(tokens.idToken),'late token in the live redaction list');
  assert.ok(seen.redactions.includes(seen.env.CLAUDE_CODE_OAUTH_TOKEN));
});
test('stale session directories are swept by run unit liveness and a symlinked root is refused',t=>{
  const f=fixture(t);const root=prepareSessionRoot(path.join(f.dir,'sessions-sweep'));
  prepareSessionDir(root,'dead',null);prepareSessionDir(root,'alive',null);
  writeMachineSessionFile(path.join(root,'dead'),{version:1},null);
  assert.deepEqual(sweepStaleSessionDirs(root,unit=>unit.startsWith('hq-company-job-run-alive')),['dead']);
  assert.deepEqual(fs.readdirSync(root),['alive']);
  const link=path.join(f.dir,'sessions-link');fs.symlinkSync(root,link);
  assert.throws(()=>sweepStaleSessionDirs(link),/session_runtime_symlink/);
  assert.throws(()=>prepareSessionRoot(path.join(link,'child')),/session_runtime_symlink/);
  assert.throws(()=>prepareSessionDir(root,'alive',null),/session_dir_exists/);
  assert.throws(()=>writeMachineSessionFile(link,{version:1},null),/session_runtime_symlink/);
});

// A job whose secrets step, precondition or session fails is never recorded as
// succeeded, and its receipt says why in a short reason that carries no value.
import { apiClient as liveApiClient, Refusal as RunnerRefusal, processFailureReason } from '../lib/company-jobs.mjs';
const brokerError=(status,apiCode)=>{const e=new RunnerRefusal(`company_api_${status}`);e.status=status;if(apiCode)e.apiCode=apiCode;return e;};
function secretFixture(t,fail,names=['API_KEY']){
 const f=fixture(t);f.j.context={companyJob:{secrets:names}};f.j.contentDigest=contentDigest(f.j);
 const sent=[];f.r.api=async(op,b)=>{if(op==='secret'){if(b.secretName===names.at(-1))throw fail;return {value:'SENTINEL_SECRET'};}sent.push({op,...b});return {ok:true};};
 return {...f,sent};
}
test('a secrets step the broker refuses is blocked with secret_denied, never succeeded, and says which secret',async t=>{
 const f=secretFixture(t,brokerError(403));
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_B));
 assert.equal(receipt.outcome,'blocked');assert.notEqual(receipt.outcome,'succeeded');assert.equal(processStatus('run',receipt),1);
 assert.equal(receipt.errorCode,'secret_denied');assert.equal(receipt.blockedSecret,'API_KEY');assert.equal(f.executed(),0);
 assert.equal(receipt.reason,'Secret API_KEY was not released: the secret broker denied access (HTTP 403).');
 const [{op,...body}]=f.sent;assert(serverAcceptsReport(body));assert.equal(body.outcome,'blocked');assert.equal(body.errorCode,'secret_denied');assert.equal(body.reason,receipt.reason);
});
test('a broker error that is not a denial keeps its status and code instead of secret_denied',async t=>{
 const f=secretFixture(t,brokerError(503,'company_workload_unavailable'));
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_B));
 assert.equal(receipt.outcome,'blocked');assert.equal(receipt.errorCode,'secret_unavailable');assert.equal(f.executed(),0);
 assert.equal(receipt.reason,'Secret API_KEY was not released: the secret broker returned HTTP 503 (company_workload_unavailable).');
 const [{op,...body}]=f.sent;assert(serverAcceptsReport(body));assert.equal(body.errorCode,'secret_unavailable');assert.equal(body.reason,receipt.reason);
});
test('a broker that cannot be reached is named by error class, never by message',async t=>{
 const net=new TypeError('fetch failed SENTINEL_SECRET');net.cause={code:'ECONNRESET'};
 const f=secretFixture(t,net,['FIRST_KEY','API_KEY']);
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([a.outcome,a.errorCode,a.blockedSecret],['blocked','secret_unavailable','API_KEY']);
 assert.equal(a.reason,'Secret API_KEY was not released: the secret broker could not be reached (TypeError ECONNRESET).');
 assert(!JSON.stringify(a).includes('SENTINEL_SECRET'));
 const g=secretFixture(t,new RunnerRefusal('machine_token_timeout'));
 const b=await g.r.runDelivery(g.j,g.delivery(RUN_B));
 assert.deepEqual([b.outcome,b.errorCode],['blocked','secret_unavailable']);
 assert.equal(b.reason,'Secret API_KEY was not released: the secret broker could not be reached (machine_token_timeout).');
});
test('a failed precondition is failed with its exit status and last error line, redacted',async t=>{
 const f=fixture(t);f.j.script='hq secrets get API_KEY';f.j.contentDigest=contentDigest(f.j);
 const token='eyJ'+'a'.repeat(60);
 f.r.execute=async(_c,_a,o)=>{if(o.unit.endsWith('-pre.service'))return {code:3,text:'',stderr:`starting\nError: No valid HQ session (token ${token})\n`};throw new Error('session must not run');};
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([receipt.outcome,receipt.errorCode],['failed','precondition_failed']);
 assert.equal(receipt.reason,'Precondition script exited with status 3: Error: No valid HQ session (token [REDACTED])');
 const [{op,...body}]=f.calls.filter(c=>c.action==='report');assert(serverAcceptsReport(body));assert.equal(body.reason,receipt.reason);
 f.r.execute=async()=>({code:124,text:'',stderr:''});
 const timed=await f.r.runDelivery(f.j,f.delivery(RUN_B,'2026-01-02T17:00:00Z'));
 assert.deepEqual([timed.outcome,timed.errorCode],['timeout','timeout']);assert.match(timed.reason,/^Precondition script exceeded its \d+s time limit\.$/);
});
test('a job session that exits non-zero is failed with session_failed and a bounded reason',async t=>{
 const f=fixture(t);let next={code:2,text:JSON.stringify({disposition:'error',text:'hq-agent-session: provider codex is not installed'}),stderr:''};
 f.r.execute=async()=>next;
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([a.outcome,a.errorCode,a.exitCode],['failed','session_failed',2]);
 assert.equal(a.reason,'Job session exited with status 2: hq-agent-session: provider codex is not installed');
 next={code:1,text:'',stderr:'line one\nfatal: SENTINEL_SECRET rejected\n'};
 f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);
 const b=await f.r.runDelivery(f.j,f.delivery(RUN_B,'2026-01-02T17:00:00Z'));
 assert.equal(b.reason,'Job session exited with status 1: fatal: [REDACTED] rejected');
 next={code:124,text:'',stderr:''};
 const c=await f.r.runDelivery(f.j,f.delivery('c'.repeat(64),'2026-01-03T01:00:00Z'));
 assert.deepEqual([c.outcome,c.errorCode],['timeout','timeout']);assert.match(c.reason,/^Job session exceeded its \d+s time limit\.$/);
 for(const r of f.calls.filter(x=>x.action==='report')){const {op,...body}=r;assert(serverAcceptsReport(body),JSON.stringify(body));}
});
// Company Outpost "main", 2026-11-23: claude exited 1 with only this line on stdout.
const providerFailed=line=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text:`hq-agent-session: provider failed (exit 1): ${line}`,artifacts:[]}),stderr:''});
const reportFor=(f,runId)=>{const r=f.calls.filter(c=>c.action==='report'&&c.runId===runId).at(-1);const {op,...body}=r;return body;};
test('a provider usage limit is usage_limit, keeps the reset time and says when the job runs again',async t=>{
 const f=fixture(t);f.r.c.provider='claude';f.r.providerSignIn=async()=>null;f.r.execute=async()=>providerFailed("You've hit your weekly limit · resets 12am (UTC)");
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([a.outcome,a.errorCode,a.exitCode,a.usageLimitKind,a.usageLimitReset],['failed','usage_limit',1,'usage','12am (UTC)']);
 assert.equal(a.reason,"Claude usage limit reached: You've hit your weekly limit · resets 12am (UTC). The limit resets 12am (UTC); the job runs again at its next scheduled time after the reset. To run sooner, add usage to the Outpost's Claude account.");
 const body=reportFor(f,RUN_A);assert(serverAcceptsReport(body),JSON.stringify(body));
 assert.equal(body.errorCode,'usage_limit');assert.match(body.errorCode,/^[a-z0-9_]{1,80}$/);assert.equal(body.reason,a.reason);
 assert.equal(processStatus('run',a),1);
});
test('a provider spend limit asks for a higher spend limit and never waits for a reset',async t=>{
 const f=fixture(t);f.r.c.provider='claude';f.r.providerSignIn=async()=>null;f.r.execute=async()=>providerFailed("You’ve hit your monthly spend limit · resets 12am (UTC)");
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([a.outcome,a.errorCode,a.usageLimitKind,a.usageLimitReset],['failed','usage_limit','spend',undefined]);
 assert.match(a.reason,/^Claude spend limit reached: .*Raise the spend limit for the Outpost's Claude account, then run the job again\./);
 assert.doesNotMatch(a.reason,/https?:|runs again at its next scheduled time/);
 assert.equal(reportFor(f,RUN_A).errorCode,'usage_limit');
});
test('another service limit line, a quoted copy or a rate limit stays session_failed',async t=>{
 const lines=[
  "You've hit your Mailchimp contact limit · resets Dec 1",
  'Usage limit exceeded for the Tavily search API',
  "You've hit your GitHub Actions spending limit",
  "You've reached your API rate limit. Try again in 30 seconds",
  'The digest says "You\'ve hit your weekly limit · resets 12am (UTC)"',
  "Error: job step failed after You've hit your weekly limit",
  "You've hit your plan limit · resets Dec 1",
  "You've hit your monthly limit · resets Dec 1 (Mailchimp)",
  'daily limit exceeded: Google Sheets API quota',
  "You've hit your weekly limit · resets Dec 1 (Mailchimp)",
  "Usage limit reached for the Tavily search API",
  "Spending cap reached on the SendGrid plan",
 ];
 const f=fixture(t);let i=0;
 for(const line of lines){
  f.r.execute=async()=>providerFailed(line);
  const runId=(i%16).toString(16).repeat(64);const day=String(i+2).padStart(2,'0');i++;
  const a=await f.r.runDelivery(f.j,f.delivery(runId,`2026-01-${day}T01:00:00Z`));
  assert.deepEqual([a.outcome,a.errorCode,a.usageLimitKind],['failed','session_failed',undefined],line);
  assert.equal(reportFor(f,runId).errorCode,'session_failed',line);
 }
 // The limit sentence anywhere outside the provider-failure text is not read.
 f.r.execute=async()=>({code:1,text:'',stderr:"You've hit your weekly limit · resets 12am (UTC)\n"});
 const b=await f.r.runDelivery(f.j,f.delivery('f'.repeat(64),'2026-01-25T01:00:00Z'));
 assert.equal(b.errorCode,'session_failed');
});
test('usageLimitRefusal reads the Claude and Codex refusal sentences and their resets',()=>{
 assert.deepEqual(usageLimitRefusal("hq-agent-session: provider failed (exit 1): You've hit your session limit · resets 3pm (UTC)"),{kind:'usage',line:"You've hit your session limit · resets 3pm (UTC)",resetsAt:'3pm (UTC)'});
 assert.equal(usageLimitRefusal('hq-agent-session: provider failed (exit 1): Claude AI usage limit reached|999999999').resetsAt,'2001-09-09T01:46:39.000Z');
 assert.equal(usageLimitRefusal('hq-agent-session: provider failed (exit 1): usage limit reached').kind,'usage');
 const codex=usageLimitRefusal("hq-agent-session: provider failed (exit 1): ERROR: You've hit your usage limit. Upgrade to Pro (https://openai.com/chatgpt/pricing), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 3:15 PM.");
 assert.equal(codex.kind,'usage');assert.equal(codex.resetsAt,'3:15 PM');assert.doesNotMatch(codex.line,/https?:/);
 assert.equal(codex.line,"ERROR: You've hit your usage limit. Upgrade to Pro ([link]), visit [link] to purchase more credits or try again at 3:15 PM.");
 assert.equal(usageLimitRefusal('hq-agent-session: provider failed (exit 1): Spending cap reached').kind,'spend');
 assert.equal(usageLimitRefusal("You've hit your weekly limit · resets 12am (UTC)"),null);
 assert.equal(usageLimitRefusal('hq-agent-session: provider failed (exit 1)'),null);
 assert.equal(usageLimitRefusal(undefined),null);
});
// The real hq-agent-session text builder, so the shell filter and this classifier are tested together.
const SESSION_SH=new URL('../hq-agent-session.sh',import.meta.url).pathname;
function realFailureText(t,provider,{stdout='',stderr=''}){
 const rd=fs.mkdtempSync(path.join(os.tmpdir(),'cj-provider-'));t.after(()=>fs.rmSync(rd,{recursive:true,force:true}));
 fs.writeFileSync(path.join(rd,'provider.stdout'),stdout);fs.writeFileSync(path.join(rd,'provider.stderr'),stderr);
 const fns='session_failure_strip_controls session_failure_utf8_cut session_failure_scrub_links session_provider_limit_sentence session_claude_cli_error_line session_provider_limit_from_stderr session_provider_failure_text';
 const script=`set -euo pipefail\nfor fn in ${fns}; do eval "$(sed -n "/^$fn() {/,/^}/p" "$1")"; done\nsession_provider_failure_text "$2" 1 "$3"`;
 const r=spawnSync('bash',['-c',script,'bash',SESSION_SH,rd,provider],{encoding:'utf8'});
 assert.equal(r.status,0,r.stderr);return r.stdout;
}
test('every Claude limit sentence on stdout passes hq-agent-session and is classified usage_limit',async t=>{
 const cases=[
  ['usage limit reached','usage',undefined],
  ['Usage limit reached','usage',undefined],
  ['Claude usage limit reached. Your limit will reset at 5pm.','usage','5pm'],
  ['Claude AI usage limit reached|999999999','usage','2001-09-09T01:46:39.000Z'],
  ['5-hour limit reached ∙ resets 2am','usage','2am'],
  ['Weekly limit reached ∙ resets Monday 9am','usage','Monday 9am'],
  ['Session limit reached ∙ resets 3pm (Asia/Dhaka)','usage','3pm (Asia/Dhaka)'],
  ["You're out of extra usage · resets 7pm (UTC)",'usage','7pm (UTC)'],
  ['You’ve hit your weekly limit · resets 12am (UTC)','usage','12am (UTC)'],
  ["You've hit your session limit · resets 3pm (UTC)",'usage','3pm (UTC)'],
  ['Spending cap reached','spend',undefined],
  ['You’ve hit your monthly spend limit.','spend',undefined],
 ];
 const f=fixture(t);f.r.c.provider='claude';f.r.providerSignIn=async()=>null;let i=0;
 for(const [line,kind,reset] of cases){
  const text=realFailureText(t,'claude',{stdout:line+'\n'});
  assert.equal(text,`hq-agent-session: provider failed (exit 1): ${line}`,line);
  f.r.execute=async()=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text,artifacts:[]}),stderr:''});
  const runId=(i%16).toString(16).repeat(64);const day=String(i+2).padStart(2,'0');i++;
  const a=await f.r.runDelivery(f.j,f.delivery(runId,`2026-01-${day}T01:00:00Z`));
  assert.deepEqual([a.errorCode,a.usageLimitKind,a.usageLimitReset],['usage_limit',kind,reset],line);
 }
});
test('a Codex refusal after its stderr banner and prompt echo is classified usage_limit with the reset',async t=>{
 const echo=Array.from({length:120},(_,n)=>`Line ${n} of the prompt. A user wrote: "You've hit your weekly limit" in the thread.`).join('\n');
 const stderr=['OpenAI Codex v0.171.0 (research preview)','--------','workdir: /opt/hq-company-jobs/companies/acme','model: gpt-5.2-codex','provider: openai','approval: never','sandbox: workspace-write','reasoning effort: medium','--------','user',echo,'Execution fingerprint:','{"jobId":"job_test","runId":"r1"}',"ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at 3:15 PM.",''].join('\n');
 assert(stderr.length>4096);
 const text=realFailureText(t,'codex',{stderr});
 const f=fixture(t);
 f.r.execute=async()=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text,artifacts:[]}),stderr:''});
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([a.errorCode,a.usageLimitKind,a.usageLimitReset],['usage_limit','usage','3:15 PM']);
 assert.equal(a.reason,"Codex usage limit reached: ERROR: You've hit your usage limit. Upgrade to Pro ([link]), visit [link] to purchase more credits or try again at 3:15 PM. The limit resets 3:15 PM; the job runs again at its next scheduled time after the reset. To run sooner, add usage to the Outpost's Codex account.");
 // A codex run that fails for another reason, with the sentence only quoted in the prompt echo, stays session_failed.
 const other=realFailureText(t,'codex',{stderr:stderr.replace(/ERROR: You've hit[^\n]*/,'ERROR: stream disconnected before completion')});
 f.r.execute=async()=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text:other,artifacts:[]}),stderr:''});
 const b=await f.r.runDelivery(f.j,f.delivery(RUN_B,'2026-01-02T17:00:00Z'));
 assert.equal(b.errorCode,'session_failed');
});
test('Codex "try again later" is usage_limit with no reset, and a capitalised "Try again at" keeps the reset',()=>{
 const pf=line=>`hq-agent-session: provider failed (exit 1): ${line}`;
 assert.deepEqual(usageLimitRefusal(pf("ERROR: You've hit your usage limit. Try again later.")),{kind:'usage',line:"ERROR: You've hit your usage limit. Try again later."});
 const plus=usageLimitRefusal(pf("ERROR: You've hit your usage limit. Upgrade to Plus to continue using Codex (https://chatgpt.com/explore/plus), or try again later."));
 assert.equal(plus?.kind,'usage');assert.equal(plus.resetsAt,undefined);
 assert.equal(usageLimitRefusal(pf("ERROR: You've hit your usage limit. To get more access now, send a request to your admin or try again later."))?.kind,'usage');
 assert.equal(usageLimitRefusal(pf("You've hit your usage limit. Try again at Nov 24th, 2026 3:15 PM."))?.resetsAt,'Nov 24th, 2026 3:15 PM');
 assert.equal(usageLimitRefusal(pf("You've hit your usage limit. Try again later for the Mailchimp import.")),null);
});
test('an other-service limit-like line on stderr stays session_failed and keeps the original stderr text',async t=>{
 const text=realFailureText(t,'codex',{stderr:"starting job\nYou've reached your Mailchimp contact limit\n"});
 const f=fixture(t);
 f.r.execute=async()=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text,artifacts:[]}),stderr:''});
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.equal(a.errorCode,'session_failed');
 assert.equal(a.reason,"Job session exited with status 1: hq-agent-session: provider failed (exit 1): starting job You've reached your Mailchimp contact limit");
});
test('Codex compaction and switch-model limit lines are usage_limit',async t=>{
 const pf=line=>`hq-agent-session: provider failed (exit 1): ${line}`;
 const compact=usageLimitRefusal(pf('Error running remote compact task: You’ve hit your usage limit. Visit https://chatgpt.com/settings/usage to purchase more credits or try again at Nov 12th, 2026 7:20 AM.'));
 assert.deepEqual([compact?.kind,compact?.resetsAt],['usage','Nov 12th, 2026 7:20 AM']);
 assert.equal(usageLimitRefusal(pf('ERROR: Error running remote compact task: You’ve hit your usage limit. Try again later.'))?.kind,'usage');
 assert.equal(usageLimitRefusal(pf('Error running remote compact task: You’ve hit your Mailchimp contact limit.')),null);
 const later=usageLimitRefusal(pf("You've hit your usage limit for gpt-5.2-codex. Switch to another model now, or try again later."));
 assert.deepEqual([later?.kind,later?.resetsAt],['usage',undefined]);
 const at=usageLimitRefusal(pf("ERROR: You've hit your usage limit for gpt-5.2-codex. Switch to another model now, or try again at 3:15 PM."));
 assert.deepEqual([at?.kind,at?.resetsAt],['usage','3:15 PM']);
 // End to end through the real shell text builder.
 const text=realFailureText(t,'codex',{stderr:'OpenAI Codex v0.171.0 (research preview)\nuser\nrun the sync\nError running remote compact task: You’ve hit your usage limit. Visit https://chatgpt.com/settings/usage to purchase more credits or try again at Nov 12th, 2026 7:20 AM.\n'});
 const f=fixture(t);
 f.r.execute=async()=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text,artifacts:[]}),stderr:''});
 const a=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([a.errorCode,a.usageLimitReset],['usage_limit','Nov 12th, 2026 7:20 AM']);
});
test('in the two-part layout only the cleaned limit line is matched, never the start of stderr',async t=>{
 const f=fixture(t);let i=0;
 for(const stderr of ["Usage limit reached\nYou've hit your Mailchimp contact limit\n","ERROR: You've hit your usage limit.\nYou've reached your Brave Search usage limit\n"]){
  const text=realFailureText(t,'codex',{stderr});
  assert(text.includes('\n'),text);
  f.r.execute=async()=>({code:1,text:JSON.stringify({contractVersion:1,disposition:'error',text,artifacts:[]}),stderr:''});
  const runId=(i+10).toString(16).repeat(64);const day=String(i+2).padStart(2,'0');i++;
  const a=await f.r.runDelivery(f.j,f.delivery(runId,`2026-01-${day}T01:00:00Z`));
  assert.deepEqual([a.errorCode,a.usageLimitKind],['session_failed',undefined],stderr);
 }
});
test('success path is unchanged: granted secrets and outcome complete record succeeded with no reason',async t=>{
 const f=fixture(t);f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.equal(receipt.outcome,'succeeded');assert.equal(receipt.exitCode,0);assert.equal(receipt.errorCode,undefined);assert.equal(receipt.reason,undefined);assert.equal(receipt.blockedSecret,undefined);
 assert.equal(processStatus('run',receipt),0);
});
test('apiClient keeps the broker status and its error code on a refused call',async t=>{
 const dir=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'company-api-')));t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
 const cloud=path.join(dir,'cloud.mjs');
 fs.writeFileSync(cloud,"export const loadMachineCreds=()=>({entityType:'company-outpost',entityUid:'out_test',region:'us-east-1',clientId:'c',username:'u'}); export const getValidMachineTokens=async()=>({idToken:'id',accessToken:'access',expiresAt:Date.now()+3600000});");
 const savedEnv={...process.env},savedFetch=globalThis.fetch;
 t.after(()=>{for(const k of Object.keys(process.env))if(!(k in savedEnv))delete process.env[k];Object.assign(process.env,savedEnv);globalThis.fetch=savedFetch;});
 const replies=[[400,'{"code":"invalid_input"}'],[403,'{"outcome":"blocked","secretName":"API_KEY"}'],[502,'<html>bad gateway</html>'],[503,'{"code":"Not A Code; rm -rf"}']];
 globalThis.fetch=async()=>{const [status,body]=replies.shift();return new Response(body,{status});};
 const api=await liveApiClient({companyUid:'cmp_test',machineUid:'out_test',cloudModule:cloud,apiUrl:'https://test.invalid',hqRoot:dir,outpostId:'outpost_cmp_test',attemptId:'a',machineCredsFile:'/not-read'});
 const seen=[];for(let i=0;i<4;i++){try{await api('secret',{secretName:'API_KEY'});}catch(e){seen.push([e.code,e.status,e.apiCode??null]);}}
 assert.deepEqual(seen,[['company_api_400',400,'invalid_input'],['company_api_403',403,null],['company_api_502',502,null],['company_api_503',503,null]]);
});
test('a precondition reason keeps a long file path and cuts a dotted token',async t=>{
 const f=fixture(t);f.j.script='cat data.json';f.j.contentDigest=contentDigest(f.j);
 const jwt=['eyJ'+'h'.repeat(40),'eyJ'+'p'.repeat(40),'s'.repeat(43)].join('.');
 f.r.execute=async()=>({code:1,text:'',stderr:`cat: /var/lib/hq-company-jobs/runs/projects/quarterly-report/data.json: No such file (auth ${jwt})\n`});
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.equal(receipt.reason,'Precondition script exited with status 1: cat: /var/lib/hq-company-jobs/runs/projects/quarterly-report/data.json: No such file (auth [REDACTED].[REDACTED].[REDACTED])');
});
test('a token-like string that contains a slash is removed whole while file paths stay readable',async t=>{
 const f=fixture(t);f.j.script='deploy';f.j.contentDigest=contentDigest(f.j);
 // Never granted by the runner, so only the pattern can catch them. Every slash-separated piece is under 32 characters.
 const padded='Zm9vYmFyQmF6UXV4/Y29ycG9yYXRlU2Vj/cmV0VmFsdWU5OTk=';
 const plain='q8Xw2LmN4vB7tR1z/K9pQ3sD6fH0jY5u/aE2';
 const plus='AbCdEfGh+IjKlMn/OpQrStUvWx0123';
 const runId='d'.repeat(64);
 const lines=[`auth failed: ${padded} rejected`,`auth failed: ${plain} rejected`,`auth failed: key=${plus} rejected`,
  `cat: /var/lib/hq-company-jobs/runs/${runId}/projects/quarterly-report/data.json: No such file`];
 const expected=['auth failed: [REDACTED] rejected','auth failed: [REDACTED] rejected','auth failed: [REDACTED] rejected',
  'cat: /var/lib/hq-company-jobs/runs/[REDACTED]/projects/quarterly-report/data.json: No such file'];
 for(let i=0;i<lines.length;i++){
  f.r.execute=async()=>({code:1,text:'',stderr:lines[i]+'\n'});
  const receipt=await f.r.runDelivery(f.j,f.delivery(String(i).repeat(64),`2026-01-0${2+i}T01:00:00Z`));
  assert.equal(receipt.outcome,'failed');assert.equal(receipt.reason,`Precondition script exited with status 1: ${expected[i]}`);
  for(const piece of [padded,plain,plus].flatMap(s=>s.split('/')))assert(!receipt.reason.includes(piece),`piece ${piece} survived`);
 }
});
test('the 500-character cap holds after token removal and no token piece survives the cut',async t=>{
 const f=fixture(t);f.j.script='deploy';f.j.contentDigest=contentDigest(f.j);
 const tokens=Array.from({length:30},(_,i)=>`Zm9vYmFyQmF6UXV${i%10}/Y29ycG9yYXRlU2Vj/cmV0VmFsdWU5OTk=`);
 f.r.execute=async()=>({code:1,text:'',stderr:'error '+tokens.map(s=>`word ${s}`).join(' ')+'\n'});
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert(receipt.reason.length<=500);assert(receipt.reason.startsWith('Precondition script exited with status 1: error word [REDACTED] word'));
 for(const piece of tokens.flatMap(s=>s.split('/')))assert(!receipt.reason.includes(piece),`piece ${piece} survived`);
});
test('a slash token after an underscored KEY= is removed and the key stays readable',()=>{
 const tok='Zm9vYmFyQmF6UXV4/Y29ycG9yYXRlU2Vj/cmV0VmFsdWU5OTk=';
 for(const [line,want] of [[`AWS_SECRET_ACCESS_KEY=${tok}`,'AWS_SECRET_ACCESS_KEY=[REDACTED]'],[`--api_token=${tok} rejected`,'--api_token=[REDACTED] rejected'],[`env HQ_KEY=${tok}.`,'env HQ_KEY=[REDACTED]'],
  [`api-key-${tok}`,'api-key-[REDACTED]'],[`${tok}.json`,'[REDACTED].json'],[`GET /v1/tokens/${tok}/info.json`,'GET [REDACTED].json'],[`${tok}-expired`,'[REDACTED]-expired']]){
  const reason=processFailureReason('Job session',{code:1,text:'',stderr:line+'\n'},60);
  assert.equal(reason,`Job session exited with status 1: ${want}`);
  for(const piece of tok.split('/'))assert(!reason.includes(piece),`piece ${piece} survived`);
 }
});
test('common file paths in a failure line stay readable',()=>{
 const paths=['/usr/include/c++/12/bits/stl_vector.h:1021','node_modules/.pnpm/react-dom+react@18.2.0/node_modules/react-dom/index.js',
  '/srv/app/Projects/MyApp2024Backend/src/server.ts','/opt/data/2026/11/13/Report_Q4_2026_FinalVersion.csv','--prefix=/opt/hq/lib/node_modules/hq-cli',
  '--config=/etc/myapp/config/production/settings','WORKDIR=/srv/runner/work/MyProject/MyProject/src','/opt/homebrew/Cellar/gcc/14/include/c++/14/bits/stl_vector.h',
  '/usr/local/include/boost/asio/detail/impl/socket+ops.ipp','--configuration=/opt/build/release/artifacts/output','--outputDirectory=/srv/build/release/artifacts'];
 for(const p of paths)assert.equal(processFailureReason('Precondition script',{code:2,text:'',stderr:`ENOENT ${p}\n`},240),`Precondition script exited with status 2: ENOENT ${p}`);
});
test('a broker answer with no value is failed with invalid_secret and a reason',async t=>{
 const f=fixture(t);f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);
 const inner=f.r.api;f.r.api=async(op,b)=>op==='secret'?{value:''}:inner(op,b);
 const receipt=await f.r.runDelivery(f.j,f.delivery(RUN_A));
 assert.deepEqual([receipt.outcome,receipt.errorCode,receipt.blockedSecret],['failed','invalid_secret','API_KEY']);
 assert.equal(receipt.reason,'Secret API_KEY was not released: the secret broker returned no value.');assert.equal(f.executed(),0);
});
test('slash-style vault names stay refused until the secret broker accepts them',()=>{
 // hq secrets allows PROD/DB_PASSWORD, but the company secret broker accepts only ^[A-Za-z][A-Za-z0-9_-]{0,127}$.
 assert.throws(()=>options({context:{companyJob:{secrets:['PROD/DB_PASSWORD']}}}),/invalid_secret_names/);
});
const ADDITIONAL_ID='opc_01M7JSHDWBGX5ACJS1EC4VBMAM';
const OTHER_ADDITIONAL_ID='opc_01M7JSHDWBGX5ACJS1EC4VBMAN';
function boxConfig(outpostId){return {companyUid:'cmp_test',companySlug:'test',machineUid:'out_test',outpostId,instanceId:'i-test',attemptId:'attempt1',hqRoot:'/opt/hq-company-jobs',stateDir:'/var/lib/hq-company-jobs/state',unitDir:'/var/lib/hq-company-jobs/units',machineCredsFile:'/etc/hq/company-machine.json',cloudModule:'/opt/hq/cloud.mjs',apiUrl:'https://api.example.test',provider:'claude'};}
const refusedWith=code=>e=>e instanceof Refusal&&e.code===code;
test('validateConfig accepts the first company Outpost id',()=>{assert.equal(validateConfig(boxConfig('outpost_cmp_test')).outpostId,'outpost_cmp_test');});
test('validateConfig accepts an additional company Outpost id',()=>{assert.equal(validateConfig(boxConfig(ADDITIONAL_ID)).outpostId,ADDITIONAL_ID);});
for(const bad of ['opc_01m7jshdwbgx5acjs1ec4vbmam','opc_01M7JSHDWBGX5ACJS1EC4VBMA','opc_01M7JSHDWBGX5ACJS1EC4VBMAMM','opc_01M7JSHDWBGX5ACJS1EC4VBMAI','opc_01M7JSHDWBGX5ACJS1EC4VBMAL','opc_01M7JSHDWBGX5ACJS1EC4VBMAO','opc_01M7JSHDWBGX5ACJS1EC4VBMAU','opc_','opc__01M7JSHDWBGX5ACJS1EC4VBMA','opc_01M7JSHDWBGX5ACJS1EC4VBMAM\n','xopc_01M7JSHDWBGX5ACJS1EC4VBMAM','',undefined,null,42,[ADDITIONAL_ID],{toString:()=>ADDITIONAL_ID}])test(`validateConfig rejects malformed Outpost id ${JSON.stringify(bad)}`,()=>{assert.throws(()=>validateConfig(boxConfig(bad)),refusedWith('invalid_host_binding'));});
for(const foreign of ['outpost_cmp_other','outpost_cmp_testx','outpost_'])test(`validateConfig rejects another company's first Outpost id ${foreign}`,()=>{assert.throws(()=>validateConfig(boxConfig(foreign)),refusedWith('invalid_host_binding'));});
function boxJobFor(c,agentUid,targetOutpostId=agentUid){const j={ownerKind:'company-outpost',companyUid:c.companyUid,agentUid,jobId:'job_abc',acceptedRevision:'revision1',status:'active',prompt:'do work',target:{machineUid:c.machineUid,outpostId:targetOutpostId,instanceId:c.instanceId,attemptId:c.attemptId},acceptedAt:'2026-01-01T00:00:00Z',schedule:{kind:'recurring',cron:'cron(0 9 * * ? *)',timezone:'UTC'}};j.contentDigest=contentDigest(j);return j;}
test('acceptedJob accepts a job for this first Outpost',()=>{const c=boxConfig('outpost_cmp_test');assert.equal(acceptedJob(c,boxJobFor(c,'outpost_cmp_test')).jobId,'job_abc');});
test('acceptedJob accepts a job for this additional Outpost',()=>{const c=boxConfig(ADDITIONAL_ID);assert.equal(acceptedJob(c,boxJobFor(c,ADDITIONAL_ID)).jobId,'job_abc');});
test('acceptedJob rejects a job owned by another Outpost of the same company',()=>{const c=boxConfig(ADDITIONAL_ID);
 assert.throws(()=>acceptedJob(c,boxJobFor(c,OTHER_ADDITIONAL_ID)),refusedWith('not_accepted'));
 assert.throws(()=>acceptedJob(c,boxJobFor(c,'outpost_cmp_test')),refusedWith('not_accepted'));
 assert.throws(()=>acceptedJob(c,boxJobFor(c,ADDITIONAL_ID,OTHER_ADDITIONAL_ID)),refusedWith('wrong_target'));
 const first=boxConfig('outpost_cmp_test');assert.throws(()=>acceptedJob(first,boxJobFor(first,ADDITIONAL_ID)),refusedWith('not_accepted'));});
test('acceptedJob rejects a job for another company',()=>{const c=boxConfig(ADDITIONAL_ID);assert.throws(()=>acceptedJob(c,{...boxJobFor(c,ADDITIONAL_ID),companyUid:'cmp_other'}),refusedWith('not_accepted'));});
test('acceptedJob rejects a job without an owning Outpost even when the config has none',()=>{const c={...boxConfig(ADDITIONAL_ID),outpostId:undefined};const j=boxJobFor(c,undefined);delete j.agentUid;delete j.target.outpostId;j.contentDigest=contentDigest(j);assert.throws(()=>acceptedJob(c,j),refusedWith('not_accepted'));});

// Start-only-due-work (hq-core-staging#2396). Clocks are injected; nothing waits on a real timer.
function onceFixture(t,{at='2026-01-02T01:00:00Z',now='2026-01-02T01:30:00Z'}={}){
 const f=fixture(t);f.j.schedule={kind:'once',at,timezone:'UTC'};f.j.contentDigest=contentDigest(f.j);
 f.r.clock=()=>Date.parse(now);f.d=f.delivery('once1',at);
 // Never consult the host's systemd and never sleep for real: a live job unit on a Linux
 // test host would otherwise make the lock wait run its full 60 s.
 f.r.unitsActive=()=>false;f.r.sleepFn=async()=>{};
 f.started=()=>f.units.some(a=>a.join(' ')===`start --no-block hq-company-job-${f.j.jobId}.service`);
 return f;
}
// hook_engine_missing shares the same list and code path; lastSettled is covered for it below.
for (const code of SIGN_IN_RETRY_CODES.filter(c=>c.startsWith('provider_'))) {
 test('a one-time run blocked by '+code+' is started again by reconcile and runs once after sign-in',async t=>{
  const f=onceFixture(t);
  f.r.providerSignIn=async()=>{throw new Refusal(code);};
  const blocked=await f.r.runDelivery(f.j,f.d);
  assert.equal(blocked.outcome,'blocked');assert.equal(f.executed(),0);
  f.units.length=0;await f.r.reconcile();
  assert.equal(f.started(),true,'reconcile must keep starting a job whose only run is blocked on sign-in');
  f.r.providerSignIn=async()=>null;
  assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'succeeded');assert.equal(f.executed(),1);
  f.units.length=0;await f.r.reconcile();
  assert.equal(f.started(),false,'a one-time job finished on this box is not started again');
  assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'duplicate');assert.equal(f.executed(),1);
 });
}
test('lastSettled skips sign-in-blocked and manual runs; last() keeps its old meaning',t=>{
 const f=fixture(t),l=f.r.ledger;
 const ok=l.claim(f.delivery('a','2026-01-02T01:00:00Z'),100,1);l.finish(ok,{outcome:'succeeded'});
 const blocked=l.claim(f.delivery('b','2026-01-03T01:00:00Z'),100,1);l.finish(blocked,{outcome:'blocked',errorCode:'provider_not_signed_in'});
 const manual=l.claim({...f.delivery('c','2026-01-04T01:00:00Z'),requestedAt:'2026-01-04T01:00:00Z'},100,1);l.finish(manual,{outcome:'succeeded',requestedAt:'2026-01-04T01:00:00Z'});
 assert.equal(l.lastSettled(f.j.jobId),'2026-01-02T01:00:00Z');
 assert.equal(l.last(f.j.jobId),'2026-01-03T01:00:00Z');
 for(const code of SIGN_IN_RETRY_CODES){
  const g=fixture(t),m=g.r.ledger,c=m.claim(g.delivery('x','2026-01-05T01:00:00Z'),100,1);m.finish(c,{outcome:'blocked',errorCode:code});
  assert.equal(m.lastSettled(g.j.jobId),undefined,code+' is still owed');
 }
});
test('a crashed or rebooted run does not block the next occurrence of its job',t=>{
 const f=fixture(t),l=f.r.ledger,first=f.delivery('first','2026-01-02T01:00:00Z'),next=f.delivery('next','2026-01-02T17:00:00Z');
 const claim=l.claim(first,10_000_000,1);l.executing(claim);
 l.db.prepare('UPDATE runs SET owner_identity=? WHERE run_id=?').run('owner-at-start','first');
 assert.equal(l.previousRunActive(next,2,()=> 'owner-at-start'),true,'a live owner blocks');
 assert.equal(l.previousRunActive(next,2,()=>null),false,'a dead owner does not block');
 assert.equal(l.previousRunActive(next,2,()=> 'pid-reused-by-another-process'),false,'a reused pid does not block');
 assert.equal(l.previousRunActive(first,2,()=> 'owner-at-start'),false,'a run never blocks itself');
 l.db.prepare('UPDATE runs SET owner_identity=NULL').run();
 assert.equal(l.previousRunActive(next,2,()=>null),true,'a row from an older runner blocks until it expires');
 assert.equal(l.previousRunActive(next,20_000_000,()=>null),false,'an expired claim never blocks');
});
test('an already-run delivery answers duplicate without joining the lock queue',async t=>{
 const f=fixture(t);f.r.unitsActive=()=>false;f.r.sleepFn=async()=>{};// no host systemd, no real sleep
 assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'succeeded');
 f.r.ledger.joinLockQueue=()=>{throw new Error('must not queue');};
 assert.equal((await f.r.runDelivery(f.j,f.delivery())).outcome,'duplicate');
});
test('lock queue: cap per box, earliest due first, dead waiters pruned',t=>{
 const f=fixture(t),l=f.r.ledger,alive=()=> 'alive';
 assert.equal(lockWaiterCap({},2),2);assert.equal(lockWaiterCap({lockWaiterCap:5},2),5);assert.equal(lockWaiterCap({},0),2);assert.equal(lockWaiterCap({},1),2,'a 1-vCPU box still has a kept place');assert.equal(lockWaiterCap({lockWaiterCap:1},4),1);
 const later=1_000_000;// both runs overdue, so both may use the kept place
 assert.equal(l.joinLockQueue({runId:'late',cap:2,due:200,now:later,identityOf:alive}),true);
 assert.equal(l.joinLockQueue({runId:'early',cap:2,due:100,now:later+1,identityOf:alive}),true);
 assert.equal(l.joinLockQueue({runId:'third',cap:2,due:50,now:later+2,identityOf:alive}),false,'refused at the cap');
 assert.equal(l.firstInLine('early',alive,later+2),true);assert.equal(l.firstInLine('late',alive,later+2),false);
 assert.equal(l.firstInLine('early',()=>null,later+2),true,'an empty queue lets anyone try');
 assert.equal(l.waiterCount(()=>null,later+2),0,'dead waiters are pruned');
});
test('reconcile starts catch-up work only into free lock-queue places',async t=>{
 const f=onceFixture(t);f.c.lockWaiterCap=1;
 f.r.ledger.joinLockQueue({runId:'someone-else',cap:1,due:1,now:f.r.clock()});
 f.units.length=0;let result=await f.r.reconcile();
 assert.equal(f.started(),false);assert.equal(result.catchUpDue,1);assert.equal(result.catchUpStarted,0);
 f.r.ledger.leaveLockQueue('someone-else');
 f.units.length=0;result=await f.r.reconcile();
 assert.equal(f.started(),true);assert.equal(result.catchUpStarted,1);
});
test('an edit after the last run moves the owed count: an occurrence before the edit is not owed',t=>{
 const f=fixture(t),l=f.r.ledger;
 f.j.schedule={kind:'recurring',cron:'cron(0 9 * * ? *)',timezone:'UTC'};
 // Ran at 09:00 on Jan 2.
 const ran=l.claim({...f.delivery('ran','2026-01-02T09:00:00Z'),jobId:f.j.jobId},100,1);l.finish(ran,{outcome:'succeeded'});
 // At noon the job is edited to 10:00 daily; the server refuses any occurrence before the edit (not_due).
 const edited={...f.j,acceptedAt:'2026-01-02T12:00:00Z',schedule:{kind:'recurring',cron:'cron(0 10 * * ? *)',timezone:'UTC'}};
 edited.contentDigest=contentDigest(edited);
 assert.equal(f.r.catchUpDue(edited,Date.parse('2026-01-02T12:30:00Z')),false,'10:00 today was before the edit: not owed');
 assert.equal(f.r.catchUpDue(edited,Date.parse('2026-01-03T09:59:00Z')),false,'nothing due before 10:00 tomorrow');
 assert.equal(f.r.catchUpDue(edited,Date.parse('2026-01-03T10:01:00Z')),true,'owed once 10:00 tomorrow passes');
 // Without an edit (acceptedAt before the last run) the last run still decides.
 assert.equal(f.r.catchUpDue(f.j,Date.parse('2026-01-02T12:30:00Z')),false);
 assert.equal(f.r.catchUpDue(f.j,Date.parse('2026-01-03T09:01:00Z')),true);
});
test('edited jobs do not take every catch-up place from a job that is truly due',async t=>{
 const f=onceFixture(t);f.c.lockWaiterCap=1;// one place
 const now=f.r.clock();
 // Two daily jobs edited 30 minutes ago to a time that already passed today: nothing owed.
 const editedJobs=['job_e1','job_e2'].map(id=>{const j={...f.j,jobId:id,acceptedAt:new Date(now-30*60_000).toISOString(),schedule:{kind:'recurring',cron:'cron(0 0 * * ? *)',timezone:'UTC'}};j.contentDigest=contentDigest(j);return j;});
 f.r.api=async(op,body)=>body.action==='reconcile'?{jobs:[...editedJobs,f.j],pending:[],recoverable:[]}:null;
 f.units.length=0;const result=await f.r.reconcile();
 assert.equal(result.catchUpDue,1,'only the one-time job is owed');
 assert.equal(f.started(),true,'the truly due job gets the place');
 for(const j of editedJobs)assert(!f.units.some(a=>a.join(' ')===`start --no-block hq-company-job-${j.jobId}.service`));
});
test('a failed history read warns and still starts catch-up work',async t=>{
 const f=onceFixture(t);const warnings=[];f.r.warn=line=>warnings.push(line);
 f.r.ledger.lastSettled=()=>{throw Object.assign(new Error('disk'),{code:'SQLITE_IOERR'});};
 f.units.length=0;await f.r.reconcile();
 assert.equal(f.started(),true);assert(warnings.some(w=>w.includes('catch_up_check_failed')));
});

// Follow-ups to #2396 review round 2. Clock, sleep and identity are injected; nothing waits on a real timer.
function manyOnce(t,n,{cap=1}={}){
 const f=onceFixture(t);f.c.lockWaiterCap=cap;let now=Date.parse('2026-01-02T01:30:00Z');f.r.clock=()=>now;
 const jobs=Array.from({length:n},(_,i)=>{const j={...f.j,jobId:`job_m${i}`,acceptedAt:new Date(Date.parse('2026-01-01T00:00:00Z')+i*1000).toISOString()};j.contentDigest=contentDigest(j);return j;});
 const deliveryFor=j=>({...f.delivery(`run_${j.jobId}`,f.j.schedule.at),jobId:j.jobId});
 f.r.api=async(op,body)=>{if(body.action==='reconcile')return {jobs,pending:[],recoverable:[]};return null;};
 const started=()=>f.units.filter(a=>a[0]==='start').map(a=>a[2].replace(/^hq-company-job-|\.service$/g,''));
 return {...f,jobs,deliveryFor,started,tick:(ms=60_000)=>{now+=ms;}};
}
test('owed jobs take turns for catch-up places instead of the same oldest job every minute',async t=>{
 const f=manyOnce(t,3,{cap:1});const order=[];
 for(let i=0;i<4;i++){f.units.length=0;await f.r.reconcile();order.push(...f.started());f.tick();}
 assert.deepEqual(order,['job_m0','job_m1','job_m2','job_m0']);
});
test('more jobs blocked on sign-in than the cap: each runs exactly once after sign-in, oldest first',async t=>{
 const f=manyOnce(t,3,{cap:1});
 f.r.providerSignIn=async()=>{throw new Refusal('provider_not_signed_in');};
 for(const j of f.jobs)assert.equal((await f.r.runDelivery(j,f.deliveryFor(j))).outcome,'blocked');
 assert.equal(f.executed(),0);
 f.r.providerSignIn=async()=>null;const ran=[];
 for(let i=0;i<4;i++){
  f.units.length=0;await f.r.reconcile();
  for(const id of f.started()){const j=f.jobs.find(x=>x.jobId===id);assert.equal((await f.r.runDelivery(j,f.deliveryFor(j))).outcome,'succeeded');ran.push(id);}
  f.tick();
 }
 assert.deepEqual(ran,['job_m0','job_m1','job_m2']);assert.equal(f.executed(),3);
});
// Sign-in retry backoff. The clock is stepped by hand; nothing waits for real.
function blockedOnce(t){
 const f=onceFixture(t);let now=Date.parse('2026-01-02T01:30:00Z');f.r.clock=()=>now;
 let stamp=0;f.r.signInStamp=()=>stamp;
 f.r.providerSignIn=async()=>{throw new Refusal('provider_not_signed_in');};
 // A started unit runs the delivery (blocked again) at the same minute, as the box does,
 // unless run=false: the start was refused or lost the lock wait and nothing ran.
 const tick=async(run=true)=>{f.units.length=0;await f.r.reconcile();const s=f.started();if(s&&run)await f.r.runDelivery(f.j,f.d);now+=60_000;return s;};
 return {...f,tick,now:()=>now,setStamp:v=>{stamp=v;}};
}
test('a job blocked on sign-in is retried every minute at first, then every 15 minutes',async t=>{
 assert.equal(SIGN_IN_RETRY_FAST_MS,10*60_000);assert.equal(SIGN_IN_RETRY_SLOW_MS,15*60_000);
 const f=blockedOnce(t);
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 const startedAt=[];
 for(let m=0;m<40;m++)if(await f.tick())startedAt.push(m);
 // Minutes 0-9 inside the fast window, then 15 minutes after the last start: 24 and 39.
 assert.deepEqual(startedAt,[0,1,2,3,4,5,6,7,8,9,24,39]);
});
test('a deferred retry is counted and a new sign-in starts the job at once',async t=>{
 const f=blockedOnce(t);
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 for(let m=0;m<11;m++)await f.tick();// past the fast window; last start at minute 9
 f.units.length=0;let result=await f.r.reconcile();
 assert.equal(f.started(),false);assert.equal(result.catchUpDeferred,1);assert.equal(result.catchUpDue,0);
 f.setStamp(f.now());// the box sign-in file changed after the last retry
 f.units.length=0;result=await f.r.reconcile();
 assert.equal(f.started(),true);assert.equal(result.catchUpDeferred,0);
 f.r.providerSignIn=async()=>null;
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'succeeded');
 f.units.length=0;await f.r.reconcile();assert.equal(f.started(),false,'nothing owed after the run');
});
test('a sign-in file rewritten during the failed attempt does not count as a new sign-in',async t=>{
 const f=blockedOnce(t);
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 for(let m=0;m<11;m++)await f.tick();// last start at minute 9
 const real=f.r.ledger.signInBlockedRun.bind(f.r.ledger),ended=f.now()-60_000;
 f.r.ledger.signInBlockedRun=job=>({...real(job),endedAt:ended});// the blocked attempt ended later than the start
 f.setStamp(ended-1);// file touched while that attempt ran
 f.units.length=0;assert.equal((await f.r.reconcile()).catchUpDeferred,1);
 f.setStamp(ended+1);// changed after the attempt ended: a real new sign-in
 f.units.length=0;await f.r.reconcile();assert.equal(f.started(),true);
});
test('a failed backoff check warns and does not hold the job back',async t=>{
 const f=blockedOnce(t);const warnings=[];f.r.warn=line=>warnings.push(line);
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 for(let m=0;m<11;m++)await f.tick();
 f.r.ledger.signInBlockedRun=()=>{throw Object.assign(new Error('disk'),{code:'SQLITE_IOERR'});};
 f.units.length=0;await f.r.reconcile();
 assert.equal(f.started(),true);assert(warnings.some(w=>w.includes('sign_in_backoff_check_failed')));
});
test('a refused retry is tried again the next minute instead of waiting 15 minutes',async t=>{
 const f=blockedOnce(t);
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 const startedAt=[];
 for(let m=0;m<26;m++)if(await f.tick(m!==24))startedAt.push(m);// the start at minute 24 runs nothing
 assert.deepEqual(startedAt,[0,1,2,3,4,5,6,7,8,9,24,25]);
});
test('a newer due occurrence is not held back by an older blocked one',async t=>{
 const f=blockedOnce(t);
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 for(let m=0;m<11;m++)await f.tick();
 f.units.length=0;assert.equal((await f.r.reconcile()).catchUpDeferred,1);
 // Same blocked run, but judged as an every-minute job: a newer occurrence is always due.
 const everyMinute={...f.j,acceptedAt:'2026-01-01T00:00:00Z',schedule:{kind:'recurring',cron:'rate(1 minute)',timezone:'UTC'}};
 assert(occurrencesSince(everyMinute,Date.parse(f.j.schedule.at),f.now())>0);
 assert.equal(f.r.signInBackoff(everyMinute,f.now()),false,'a newer due occurrence is never held back');
 assert.equal(f.r.signInBackoff(f.j,f.now()),true,'the one-time job itself is still deferred');
});
test('the sign-in stamp uses the later of mtime and ctime, treats a missing file as none, and fails open on other errors',async t=>{
 const f=blockedOnce(t);const warnings=[];f.r.warn=line=>warnings.push(line);
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'cj-signin-'));t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
 const file=path.join(dir,'credentials.json');fs.writeFileSync(file,'{}');fs.utimesSync(file,1,1);// mtime 1 s after epoch; ctime is now
 delete f.r.signInStamp;f.c.providerAuthFile=file;
 assert(f.r.signInStamp()>1000,'a preserved old mtime still counts through ctime');
 f.c.providerAuthFile=path.join(dir,'missing.json');assert.equal(f.r.signInStamp(),0);
 f.c.providerAuthFile=path.join(file,'child');// ENOTDIR: not a missing file
 assert.throws(()=>f.r.signInStamp());
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 for(let m=0;m<11;m++)await f.tick();
 f.units.length=0;await f.r.reconcile();
 assert.equal(f.started(),true,'a stat error retries now');assert(warnings.some(w=>w.includes('sign_in_backoff_check_failed')));
});
test('hook_engine_missing is not a sign-in problem and never backs off',t=>{
 assert(SIGN_IN_RETRY_CODES.includes('hook_engine_missing'));assert(!SIGN_IN_BACKOFF_CODES.includes('hook_engine_missing'));
 const f=fixture(t),l=f.r.ledger;
 const a=l.claim(f.delivery('h','2026-01-03T01:00:00Z'),100,1);l.finish(a,{outcome:'blocked',errorCode:'hook_engine_missing',endedAt:'2026-01-03T01:00:01Z'});
 assert.equal(l.signInBlockedRun(f.j.jobId),null);
});
test('sign-in backoff reads the latest scheduled run, skips manual runs, and starts a new window per blocked run',t=>{
 const f=fixture(t),l=f.r.ledger;
 const a=l.claim(f.delivery('a','2026-01-03T01:00:00Z'),100,1);l.finish(a,{outcome:'blocked',errorCode:'provider_not_signed_in',endedAt:'2026-01-03T01:00:01Z'});
 assert.deepEqual(l.signInBlockedRun(f.j.jobId),{runId:'a',scheduled:'2026-01-03T01:00:00Z',endedAt:Date.parse('2026-01-03T01:00:01Z')});
 const m=l.claim({...f.delivery('manual','2026-01-05T01:00:00Z'),requestedAt:'2026-01-05T01:00:00Z'},100,1);l.finish(m,{outcome:'succeeded',requestedAt:'2026-01-05T01:00:00Z'});
 assert.equal(l.signInBlockedRun(f.j.jobId)?.runId,'a','a later manual run is skipped');
 assert.equal(l.signInBlockedSince(f.j.jobId,'a',1000),1000);assert.equal(l.signInBlockedSince(f.j.jobId,'a',5000),1000,'same run keeps its window');
 assert.equal(l.signInBlockedSince(f.j.jobId,'b',9000),9000,'a different blocked run starts a new window');
 const ok=l.claim(f.delivery('c','2026-01-04T01:00:00Z'),100,1);l.finish(ok,{outcome:'succeeded'});
 assert.equal(l.signInBlockedRun(f.j.jobId),null,'a later settled run clears the block');
});
test('sign-in is checked before any secret is fetched or session minted',async t=>{
 const f=onceFixture(t);f.j.context={companyJob:{secrets:['API_KEY']}};f.j.contentDigest=contentDigest(f.j);f.d=f.delivery('once1',f.j.schedule.at);
 f.r.providerSignIn=async()=>{throw new Refusal('provider_not_signed_in');};
 assert.equal((await f.r.runDelivery(f.j,f.d)).outcome,'blocked');
 assert.equal(f.calls.filter(c=>c.op==='secret').length,0);assert.equal(f.mints.length,0);
});
test('reconcile spends no catch-up place on a job that is already running',async t=>{
 const f=onceFixture(t);const claim=f.r.ledger.claim(f.d,10_000_000,f.r.clock());assert(claim);
 f.units.length=0;await f.r.reconcile();assert.equal(f.started(),false);
});
test('the last place in line is kept for overdue work',t=>{
 const f=fixture(t),l=f.r.ledger,now=10_000_000;
 assert.equal(l.joinLockQueue({runId:'fresh1',cap:2,due:now,now}),true);
 assert.equal(l.joinLockQueue({runId:'fresh2',cap:2,due:now,now}),false,'a just-fired run cannot take the kept place');
 assert.equal(l.joinLockQueue({runId:'owed',cap:2,due:now-CATCH_UP_RESERVE_MS,now}),true,'an overdue run can');
});
test('the kept place is not held back when reconcile found nothing owed',t=>{
 const f=fixture(t),l=f.r.ledger,now=10_000_000;l.prepareForReconcile();
 l.recordOwed(0,now);
 assert.equal(l.joinLockQueue({runId:'fresh1',cap:2,due:now,now}),true);
 assert.equal(l.joinLockQueue({runId:'fresh2',cap:2,due:now,now}),true,'nothing owed: an on-time run may use the last place');
 l.leaveLockQueue('fresh2');l.recordOwed(1,now);
 assert.equal(l.joinLockQueue({runId:'fresh3',cap:2,due:now,now}),false,'owed work: the last place is kept');
 l.recordOwed(0,now-OWED_STATE_FRESH_MS-1);
 assert.equal(l.joinLockQueue({runId:'fresh4',cap:2,due:now,now}),false,'a stale count counts as owed');
 l.recordOwed(0,now+60_000);
 assert.equal(l.joinLockQueue({runId:'fresh5',cap:2,due:now,now}),false,'a count stamped in the future (clock jumped back) counts as owed');
});
test('owed count: jobs that fired seconds ago do not count, a pending run-now does',async t=>{
 const f=onceFixture(t,{at:'2026-01-02T01:29:30Z',now:'2026-01-02T01:30:00Z'});
 await f.r.reconcile();
 assert.equal(f.r.ledger.db.prepare("SELECT value FROM runner_state WHERE key='catch_up_owed'").get().value,0,'a job due 30 s ago is not overdue work');
 const runId='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
 f.r.api=async(_op,body)=>body.action==='reconcile'?{jobs:[f.j],pending:[{runId,jobId:f.j.jobId,revision:f.j.acceptedRevision}],recoverable:[]}:f.delivery();
 await f.r.reconcile();
 assert.equal(f.r.ledger.db.prepare("SELECT value FROM runner_state WHERE key='catch_up_owed'").get().value,1,'a run-now not yet completed is owed work');
});
const owedNow=f=>f.r.ledger.db.prepare("SELECT value FROM runner_state WHERE key='catch_up_owed'").get().value;
test('owed count: a running scheduled claim does not count',async t=>{
 const f=onceFixture(t);// due 30 minutes ago, so it would be overdue if it were not running
 assert(f.r.ledger.claim(f.d,10_000_000,f.r.clock()));
 await f.r.reconcile();
 assert.equal(owedNow(f),0,'the run holding the lock is running, not owed');
});
test('owed count: a run-now that is running does not count; a dead one counts only while the server lists it',async t=>{
 const f=onceFixture(t,{at:'2026-01-02T01:29:30Z',now:'2026-01-02T01:30:00Z'});
 const runId='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
 const listed={jobs:[f.j],pending:[{runId,jobId:f.j.jobId,revision:f.j.acceptedRevision}],recoverable:[]};
 f.r.api=async(_op,body)=>body.action==='reconcile'?listed:f.delivery();
 const claim=f.r.ledger.claim({...f.delivery(runId),requestedAt:'2026-01-02T01:29:00Z'},10_000_000,f.r.clock());assert(claim);
 await f.r.reconcile();
 assert.equal(owedNow(f),0,'a live claim means it is running');
 f.r.ledger.db.prepare('UPDATE runs SET owner_identity=? WHERE run_id=?').run('owner-gone',runId);
 await f.r.reconcile();
 assert.equal(owedNow(f),1,'its owner died and the server still lists it: owed, it will be recovered');
 f.r.api=async(_op,body)=>body.action==='reconcile'?{jobs:[f.j],pending:[],recoverable:[]}:f.delivery();
 await f.r.reconcile();
 assert.equal(owedNow(f),0,'once the server no longer lists it, the dead claim stops counting');
});
test('kept place through a real run: an on-time delivery is refused the last place, an overdue one runs',async t=>{
 const f=fixture(t);f.c.lockWaiterCap=2;const now=Date.now();
 f.r.unitsActive=()=>false;f.r.sleepFn=async()=>{};// no host systemd, no real sleep
 f.r.ledger.joinLockQueue({runId:'other',cap:2,due:now-3*60_000,now});
 const fresh=await f.r.runDelivery(f.j,f.delivery('fresh',new Date(now).toISOString()));
 assert.equal(fresh.outcome,'skipped_lock_busy');assert.equal(fresh.errorCode,'lock_waiters_full');
 const owed=await f.r.runDelivery(f.j,f.delivery('owed',new Date(now-5*60_000).toISOString()));
 assert.equal(owed.outcome,'succeeded');assert.equal(f.executed(),1);
});
test('a skip with no known cause reports lock_unavailable, never a waiting code',async t=>{
 const f=fixture(t);f.r.waitForRunLock=async()=>{f.r.lastLockWait=null;return null;};
 const skipped=await f.r.runDelivery(f.j,f.delivery('unknown'));
 assert.equal(skipped.outcome,'skipped_lock_busy');assert.equal(skipped.errorCode,'lock_unavailable');
 assert(!['lock_waiters_full','lock_wait_expired','previous_run_active'].includes(skipped.errorCode));
 assert(f.calls.some(c=>c.action==='report'&&c.errorCode==='lock_unavailable'),'reported to the server with that code');
});
test('busy jobs ignore a waiter row whose process is gone',t=>{
 const f=fixture(t),l=f.r.ledger,now=10_000_000;
 l.joinLockQueue({runId:'w',cap:4,due:now,job:'job_gone',now,identityOf:()=> 'id-at-join'});
 assert.equal(l.busyJobs(now,()=> 'id-at-join').has('job_gone'),true);
 assert.equal(l.busyJobs(now,()=>null).has('job_gone'),false);
});
function lockFixture(t){
 const f=fixture(t);let now=1_000_000;f.r.clock=()=>now;f.r.sleepFn=async ms=>{now+=ms;};f.r.unitsActive=()=>false;
 const warnings=[];f.r.warn=line=>warnings.push(line);
 return {...f,now:()=>now,warnings};
}
test('a waiter gives up after 60 s and reports lock_wait_expired',async t=>{
 const f=lockFixture(t);f.r.holderAlive=true;
 assert(f.r.ledger.acquireRunLock({runId:'holder',ttlMs:1e9,now:f.now(),holderAlive:true}));
 const start=f.now();
 assert.equal(await f.r.waitForRunLock('waiter',600),null);
 assert.equal(f.r.lastLockWait,'lock_wait_expired');
 assert(f.now()-start>=60_000&&f.now()-start<=65_000,'gave up between 60 and 65 s');
 assert.equal(f.r.ledger.waiterCount(),0,'left the line');
});
test('only the first in line tries the lock',async t=>{
 const f=lockFixture(t);let tries=0;const acquire=f.r.ledger.acquireRunLock.bind(f.r.ledger);
 f.r.ledger.acquireRunLock=args=>{tries++;return acquire(args);};
 f.r.ledger.joinLockQueue({runId:'older',cap:4,due:1,now:f.now()});
 assert.equal(await f.r.waitForRunLock('newer',600,500_000),null);assert.equal(tries,0);
 f.r.ledger.leaveLockQueue('older');
 assert(await f.r.waitForRunLock('newer',600,500_000));assert.equal(tries,1);
});
test('a failed queue join falls back to waiting for the lock, with a warning',async t=>{
 const f=lockFixture(t);f.r.ledger.joinLockQueue=()=>{throw Object.assign(new Error('busy'),{code:'SQLITE_BUSY'});};
 assert(await f.r.waitForRunLock('w',600));assert(f.warnings.some(w=>w.includes('lock_queue_join_failed')));
});

test('run lock compares boot and start identity when the unit is missing',t=>{
 const l=fixture(t).r.ledger, probe={alive:true,missing:true};
 assert(l.acquireRunLock({runId:'first',owner:123,ttlMs:600000,now:100,identityOf:()=> 'boot-a:start-a'}));
 assert.equal(l.acquireRunLock({runId:'live',owner:124,ttlMs:600000,now:101,unitProbe:probe,pidExists:()=>true,identityOf:()=> 'boot-a:start-a'}),null);
 assert(l.acquireRunLock({runId:'reused',owner:124,ttlMs:600000,now:102,unitProbe:probe,pidExists:()=>true,identityOf:()=> 'boot-a:start-b'}));
 l.db.prepare('UPDATE run_lock SET owner_identity=NULL').run();
 assert.equal(l.acquireRunLock({runId:'legacy',owner:125,ttlMs:600000,now:103,unitProbe:probe,pidExists:()=>true,identityOf:()=> 'boot-b:start-b'}),null);
 assert(l.acquireRunLock({runId:'gone',owner:125,ttlMs:600000,now:104,unitProbe:probe,pidExists:()=>false,identityOf:()=> 'boot-b:start-b'}));
 for(const identityOf of [()=>null,()=>{throw new Error('unreadable');}]){
   assert.equal(l.acquireRunLock({runId:'unknown',ttlMs:600000,now:105,unitProbe:probe,pidExists:()=>true,identityOf}),null);
   assert.throws(()=>l.acquireRunLock({runId:'new',ttlMs:600000,now:106,holderAlive:false,identityOf}));
 }
});

// Review fixes on top of the stack. The clock is stepped by hand; nothing waits for real.
const RUN_NOW_ID='dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const runNowUnit=f=>`hq-company-job-${f.j.jobId}-${RUN_NOW_ID}.service`;
const startedUnit=(f,file)=>f.units.some(a=>a.join(' ')===`start --no-block ${file}`);
function refusingFixture(t,apiCode,extra={}){
 const f=onceFixture(t);let now=Date.parse('2026-01-02T01:30:00Z');f.r.clock=()=>now;
 const warnings=[];f.r.warn=line=>warnings.push(line);
 const calls=[];
 f.r.api=async(_op,body)=>{
  calls.push(body.action);
  if(body.action==='reconcile')return {jobs:[f.j],pending:[],recoverable:[]};
  if(body.action==='scheduled')throw Object.assign(new Error('refused'),{status:409,...(apiCode?{apiCode}:{}),...extra});
  return f.d;
 };
 return {...f,warnings,calls,advance:ms=>{now+=ms;},now:()=>now};
}
test('a refused scheduled run logs the server code and holds a changed-run refusal for 15 minutes',async t=>{
 assert.equal(REFUSAL_RETRY_MS,15*60_000);
 const f=refusingFixture(t,'run_target_changed');
 assert.deepEqual(await f.r.scheduled(f.j),{outcome:'not_due_or_changed',code:'run_target_changed'});
 assert(f.warnings.some(w=>w.includes('"event":"scheduled_refused"')&&w.includes('"code":"run_target_changed"')));
 f.units.length=0;let result=await f.r.reconcile();
 assert.equal(f.started(),false);assert.equal(result.catchUpRefused,1);
 f.advance(REFUSAL_RETRY_MS-60_000);f.units.length=0;assert.equal((await f.r.reconcile()).catchUpRefused,1);
 f.advance(60_000);f.units.length=0;result=await f.r.reconcile();
 assert.equal(f.started(),true,'retried once the hold ends');assert.equal(result.catchUpRefused,0);
});
test('job_changed (a passing write conflict) and an unknown code are logged but never hold the job',async t=>{
 for(const code of ['job_changed',undefined]){
  const f=refusingFixture(t,code);
  assert.equal((await f.r.scheduled(f.j)).code,code??'unknown');
  assert(f.warnings.some(w=>w.includes('"event":"scheduled_refused"')));
  f.units.length=0;assert.equal((await f.r.reconcile()).catchUpRefused,0);assert.equal(f.started(),true);
 }
});
test('not_due holds catch-up starts until the server retryAfter, then starts again',async t=>{
 const retryAfterMs=Date.parse('2026-01-02T02:10:00Z');
 const f=refusingFixture(t,'not_due',{retryAfterMs});
 assert.deepEqual(await f.r.scheduled(f.j),{outcome:'not_due_or_changed',code:'not_due'});
 assert.equal(f.r.ledger.notDueUntil(f.j.jobId,f.j.acceptedRevision,f.now()),retryAfterMs);
 f.units.length=0;let result=await f.r.reconcile();
 assert.equal(f.started(),false,'no catch-up start every minute after not_due');assert.equal(result.catchUpNotDue,1);
 f.advance(retryAfterMs-f.now()-1);f.units.length=0;assert.equal((await f.r.reconcile()).catchUpNotDue,1);
 f.advance(1);f.units.length=0;result=await f.r.reconcile();
 assert.equal(f.started(),true,'started again at the time the server named');assert.equal(result.catchUpNotDue,0);
});
test('not_due without retryAfter holds for the fallback; an edit or clock jump back clears it; a past or huge retryAfter is bounded',async t=>{
 assert.equal(NOT_DUE_FALLBACK_MS,15*60_000);
 const f=refusingFixture(t,'not_due');
 await f.r.scheduled(f.j);
 assert.equal(f.r.ledger.notDueUntil(f.j.jobId,f.j.acceptedRevision,f.now()),f.now()+NOT_DUE_FALLBACK_MS);
 assert.equal(f.r.ledger.notDueUntil(f.j.jobId,'revision2',f.now()),null,'a new revision is tried at once');
 assert.equal(f.r.ledger.notDueUntil(f.j.jobId,f.j.acceptedRevision,f.now()-1),null,'a clock jump back does not hold');
 const past=refusingFixture(t,'not_due',{retryAfterMs:Date.parse('2026-01-01T00:00:00Z')});
 await past.r.scheduled(past.j);
 assert.equal(past.r.ledger.notDueUntil(past.j.jobId,past.j.acceptedRevision,past.now()),past.now()+NOT_DUE_PAST_HOLD_MS,'a fast box clock holds about a minute, not the full fallback');
 const far=refusingFixture(t,'not_due',{retryAfterMs:Date.parse('2027-06-01T00:00:00Z')});
 await far.r.scheduled(far.j);
 assert.equal(far.r.ledger.notDueUntil(far.j.jobId,far.j.acceptedRevision,far.now()),far.now()+NOT_DUE_HOLD_MAX_MS);
});
test('a rate() job timer does not ask the server again while not_due holds',async t=>{
 assert.equal(NOT_DUE_PAST_HOLD_MS,45_000);
 const retryAfterMs=Date.parse('2026-01-02T01:40:00Z');
 const f=refusingFixture(t,'not_due',{retryAfterMs});
 f.j.schedule={kind:'recurring',cron:'rate(1 minute)',timezone:'UTC'};
 assert.deepEqual(await f.r.scheduled(f.j),{outcome:'not_due_or_changed',code:'not_due'});
 f.calls.length=0;f.advance(60_000);
 assert.deepEqual(await f.r.scheduled(f.j),{outcome:'not_due_or_changed',code:'not_due_held'});
 assert.deepEqual(f.calls,[],'no server call while held');
 f.advance(retryAfterMs-f.now());
 assert.deepEqual(await f.r.scheduled(f.j),{outcome:'not_due_or_changed',code:'not_due'});
 assert.deepEqual(f.calls,['scheduled'],'asks again once the hold ends');
});
test('not_due without retryAfter holds a rate() job only until its own next due time',async t=>{
 const f=refusingFixture(t,'not_due');
 f.j.acceptedAt=new Date(f.now()-2*60_000).toISOString();
 f.j.schedule={kind:'recurring',cron:'rate(5 minutes)',timezone:'UTC'};
 await f.r.scheduled(f.j);
 assert.equal(f.r.ledger.notDueUntil(f.j.jobId,f.j.acceptedRevision,f.now()),f.now()+3*60_000,'held to the next 5-minute tick, not 15 minutes');
 const slow=refusingFixture(t,'not_due');
 slow.j.acceptedAt=new Date(slow.now()).toISOString();
 slow.j.schedule={kind:'recurring',cron:'rate(1 day)',timezone:'UTC'};
 await slow.r.scheduled(slow.j);
 assert.equal(slow.r.ledger.notDueUntil(slow.j.jobId,slow.j.acceptedRevision,slow.now()),slow.now()+NOT_DUE_FALLBACK_MS,'a slower rate still uses the fallback');
});
test('a scheduled run uses the job list reconcile just fetched instead of calling reconcile again',async t=>{
 const f=refusingFixture(t,'not_due');
 await f.r.reconcile();f.calls.length=0;
 await f.r.run(f.j.jobId,f.j.acceptedRevision);
 assert.deepEqual(f.calls,['scheduled'],'one server call per started unit, not reconcile + scheduled');
 // A stale list, or one without this revision, falls back to asking the server.
 f.advance(RECONCILE_SNAPSHOT_FRESH_MS);f.calls.length=0;
 await f.r.run(f.j.jobId,f.j.acceptedRevision);
 assert.deepEqual(f.calls,['reconcile','scheduled']);
 f.advance(-RECONCILE_SNAPSHOT_FRESH_MS);f.calls.length=0;
 await assert.rejects(()=>f.r.run(f.j.jobId,'revision2'),/revision_not_current/);
 assert.deepEqual(f.calls,['reconcile']);
});
test('an edit clears a held refusal: the new revision is tried at once',async t=>{
 const f=refusingFixture(t,'run_target_changed');
 await f.r.scheduled(f.j);
 assert.equal(f.r.ledger.refusedRecently(f.j.jobId,f.j.acceptedRevision,f.now()),'run_target_changed');
 assert.equal(f.r.ledger.refusedRecently(f.j.jobId,'revision2',f.now()),null);
 assert.equal(f.r.ledger.refusedRecently(f.j.jobId,f.j.acceptedRevision,f.now()-1),null,'a clock jump back does not hold');
});
test('an edit keeps a running run-now unit until the run ends; a delete still stops it',async t=>{
 const f=onceFixture(t,{at:'2026-01-02T01:29:30Z',now:'2026-01-02T01:30:00Z'});
 const pending={runId:RUN_NOW_ID,jobId:f.j.jobId,revision:f.j.acceptedRevision};
 let listed={jobs:[f.j],pending:[pending],recoverable:[]};
 f.r.api=async(_op,body)=>body.action==='reconcile'?listed:f.delivery(RUN_NOW_ID);
 await f.r.reconcile();
 assert(fs.existsSync(path.join(f.c.unitDir,runNowUnit(f))));
 assert(f.r.ledger.claim({...f.delivery(RUN_NOW_ID),requestedAt:'2026-01-02T01:29:00Z'},10_000_000,f.r.clock()));
 const edited={...f.j,acceptedRevision:'revision2'};edited.contentDigest=contentDigest(edited);
 listed={jobs:[edited],pending:[],recoverable:[]};
 f.units.length=0;await f.r.reconcile();
 assert(fs.existsSync(path.join(f.c.unitDir,runNowUnit(f))),'the running run-now keeps its unit after the edit');
 assert(!f.units.some(a=>a[0]==='disable'&&a[2]===runNowUnit(f)),'the running run-now is not stopped');
 f.r.ledger.db.prepare("UPDATE runs SET state='done' WHERE run_id=?").run(RUN_NOW_ID);
 f.units.length=0;await f.r.reconcile();
 assert(!fs.existsSync(path.join(f.c.unitDir,runNowUnit(f))),'removed once the run has ended');
 // A delete (the job is no longer listed) still stops a live run-now.
 const g=onceFixture(t,{at:'2026-01-02T01:29:30Z',now:'2026-01-02T01:30:00Z'});
 let gl={jobs:[g.j],pending:[{runId:RUN_NOW_ID,jobId:g.j.jobId,revision:g.j.acceptedRevision}],recoverable:[]};
 g.r.api=async(_op,body)=>body.action==='reconcile'?gl:g.delivery(RUN_NOW_ID);
 await g.r.reconcile();
 assert(g.r.ledger.claim({...g.delivery(RUN_NOW_ID),requestedAt:'2026-01-02T01:29:00Z'},10_000_000,g.r.clock()));
 gl={jobs:[],pending:[],recoverable:[]};
 g.units.length=0;await g.r.reconcile();
 assert(!fs.existsSync(path.join(g.c.unitDir,runNowUnit(g))));
 assert(g.units.some(a=>a[0]==='disable'&&a[2]===runNowUnit(g)));
});
test('a run-now blocked on sign-in stays owed: retried after a new sign-in or 15 minutes, and only while the server lists it',async t=>{
 // The job's own one-time occurrence is tomorrow, so only the run-now can be owed here.
 const f=onceFixture(t,{at:'2026-01-03T00:00:00Z',now:'2026-01-02T01:30:00Z'});
 let now=Date.parse('2026-01-02T01:30:00Z');f.r.clock=()=>now;
 let stamp=0;f.r.signInStamp=()=>stamp;
 const listed={jobs:[f.j],pending:[],recoverable:[{runId:RUN_NOW_ID,jobId:f.j.jobId,revision:f.j.acceptedRevision}]};
 let serverLists=true;
 f.r.api=async(_op,body)=>body.action==='reconcile'?(serverLists?listed:{jobs:[f.j],pending:[],recoverable:[]}):f.delivery(RUN_NOW_ID);
 f.r.providerSignIn=async()=>{throw new Refusal('provider_not_signed_in');};
 const d={...f.delivery(RUN_NOW_ID),requestedAt:'2026-01-02T01:29:00Z',requestedBy:'prs_admin'};
 assert.equal((await f.r.runDelivery(f.j,d)).outcome,'blocked');
 const ended=now;
 now+=60_000;f.units.length=0;let result=await f.r.reconcile();
 assert(fs.existsSync(path.join(f.c.unitDir,runNowUnit(f))),'the blocked run-now keeps its unit');
 assert.equal(startedUnit(f,runNowUnit(f)),false,'held while nothing changed');assert.equal(result.catchUpDeferred,1);
 assert.equal(owedNow(f),0,'a held run-now does not keep the last lock-queue place');
 stamp=ended+1;f.units.length=0;await f.r.reconcile();
 assert.equal(startedUnit(f,runNowUnit(f)),true,'a new sign-in starts it at once');
 assert.equal(owedNow(f),1,'once it may start it is owed work');
 stamp=0;now=ended+SIGN_IN_RETRY_SLOW_MS;f.units.length=0;await f.r.reconcile();
 assert.equal(startedUnit(f,runNowUnit(f)),true,'started again 15 minutes after it ended');
 f.r.providerSignIn=async()=>null;
 assert.equal((await f.r.runDelivery(f.j,d)).outcome,'succeeded','the next delivery runs it');
 f.units.length=0;await f.r.reconcile();
 assert.equal(startedUnit(f,runNowUnit(f)),false,'nothing owed once it ran');
 serverLists=false;f.units.length=0;await f.r.reconcile();
 assert(!fs.existsSync(path.join(f.c.unitDir,runNowUnit(f))),'not kept once the server stops listing it');
});
test('one unit that fails to start does not stop the others that minute',async t=>{
 const f=onceFixture(t,{at:'2026-01-02T01:00:00Z',now:'2026-01-02T01:30:00Z'});
 const warnings=[];f.r.warn=line=>warnings.push(line);
 f.r.api=async(_op,body)=>body.action==='reconcile'?{jobs:[f.j],pending:[{runId:RUN_NOW_ID,jobId:f.j.jobId,revision:f.j.acceptedRevision}],recoverable:[]}:f.delivery(RUN_NOW_ID);
 f.r.systemctl=args=>{if(args[0]==='start'&&args[2]===runNowUnit(f))throw Object.assign(new Refusal('systemctl_failed'));f.units.push(args);};
 const result=await f.r.reconcile();
 assert.equal(f.started(),true,'the scheduled catch-up still starts');
 assert.equal(result.unitStartFailed,1);assert.equal(result.errors,1,'the tick still reports the failure');assert(warnings.some(w=>w.includes('"event":"unit_start_failed"')));
});
test('a blocked run-now is dropped after 24 hours or once a later run of the job finished',async t=>{
 assert.equal(MANUAL_SIGN_IN_RETRY_WINDOW_MS,24*60*60_000);
 const f=onceFixture(t,{at:'2026-01-03T00:00:00Z',now:'2026-01-02T01:30:00Z'});
 const now=Date.parse('2026-01-02T01:30:00Z');
 f.r.providerSignIn=async()=>{throw new Refusal('provider_not_signed_in');};
 const d={...f.delivery(RUN_NOW_ID,'2026-01-02T01:29:00Z'),requestedAt:'2026-01-02T01:29:00Z',requestedBy:'prs_admin'};
 assert.equal((await f.r.runDelivery(f.j,d)).outcome,'blocked');
 assert.equal(f.r.ledger.manualSignInBlocked(RUN_NOW_ID,now+60_000),now);
 assert.equal(f.r.ledger.manualSignInBlocked(RUN_NOW_ID,now+MANUAL_SIGN_IN_RETRY_WINDOW_MS),null,'too old');
 const laterId='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
 f.r.providerSignIn=async()=>null;
 const later={...f.delivery(laterId,'2026-01-02T01:29:30Z'),requestedAt:'2026-01-02T01:29:30Z',requestedBy:'prs_admin'};
 assert.equal((await f.r.runDelivery(f.j,later)).outcome,'succeeded');
 assert.equal(f.r.ledger.manualSignInBlocked(RUN_NOW_ID,now+60_000),null,'a later run of the job finished: the blocked click is not fired again');
});
test('21 days signed out: a blocked run-now is retried for 24 hours from the click, then never again',async t=>{
 const f=onceFixture(t,{at:'2026-01-03T00:00:00Z',now:'2026-01-02T01:30:00Z'});
 let now=Date.parse('2026-01-02T01:30:00Z');f.r.clock=()=>now;f.r.signInStamp=()=>0;
 const asked=Date.parse('2026-01-02T01:29:00Z');
 f.r.api=async(_op,body)=>body.action==='reconcile'?{jobs:[f.j],pending:[],recoverable:[{runId:RUN_NOW_ID,jobId:f.j.jobId,revision:f.j.acceptedRevision}]}:f.delivery(RUN_NOW_ID);
 f.r.providerSignIn=async()=>{throw new Refusal('provider_not_signed_in');};
 const d={...f.delivery(RUN_NOW_ID,'2026-01-02T01:29:00Z'),requestedAt:'2026-01-02T01:29:00Z',requestedBy:'prs_admin'};
 assert.equal((await f.r.runDelivery(f.j,d)).outcome,'blocked');
 const startsAt=[];
 for(let h=1;h<=21*24;h++){
  now=Date.parse('2026-01-02T01:30:00Z')+h*3600_000;
  f.units.length=0;await f.r.reconcile();
  if(startedUnit(f,runNowUnit(f))){startsAt.push(now);assert.equal((await f.r.runDelivery(f.j,d)).outcome,'blocked');}
 }
 assert(startsAt.length>0,'retried while young');
 assert.deepEqual(startsAt.filter(at=>at-asked>=MANUAL_SIGN_IN_RETRY_WINDOW_MS),[],'each retry does not renew the 24 hours');
});
test('two failing units never starve a due job: they lose their turn, not the place',async t=>{
 const f=manyOnce(t,3,{cap:1});const warnings=[];f.r.warn=line=>warnings.push(line);
 const failing=new Set(['hq-company-job-job_m0.service','hq-company-job-job_m1.service']);
 f.r.systemctl=args=>{if(args[0]==='start'&&failing.has(args[2]))throw new Refusal('systemctl_failed');f.units.push(args);};
 let due=0;
 for(let m=0;m<600;m++){f.units.length=0;const result=await f.r.reconcile();if(f.started().includes('job_m2'))due++;assert(result.catchUpStarted<=1);f.tick();}
 assert.equal(due,600,'the due job gets the free place every minute');
 assert(warnings.some(w=>w.includes('"event":"unit_start_failed"')));
});
