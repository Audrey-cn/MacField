#!/usr/bin/env python3
"""WS-03 local Safari/Chrome acceptance. Exit 0 only when all required checks pass.

Chrome uses an isolated profile and a private pipe. Safari requires manual tab switching.
A missing WebGPU adapter fails the check and is reported separately.
The MP4 marker guard is deliberately conservative; it is not a codec parser.
"""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import select
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PAGE = r'''<!doctype html><meta charset="utf-8"><title>WS-03</title>
<style>body{background:#222;color:white}canvas,video{width:320px}pre{white-space:pre-wrap}</style>
<h1>WS-03 __TAB__</h1><div id="surface"></div><pre id="status">Running</pre>
<script>
'use strict';
let tab='__TAB__';const q=new URLSearchParams(location.search);
let result={tab,run:q.get('run'),browser:q.get('browser'),secure_context:isSecureContext,
 user_agent:navigator.userAgent,visibility_changes:0,visibility_events:[]};
document.addEventListener('visibilitychange',()=>{result.visibility_changes++;result.visibility_events.push({state:document.visibilityState,at_ms:performance.now()});});
const sleep=ms=>new Promise(r=>setTimeout(r,ms));
const limit=(p,ms,label)=>Promise.race([p,new Promise((_,rej)=>setTimeout(()=>rej(Error(label+' timed out')),ms))]);
function canvas(w,h){const c=document.createElement('canvas');c.width=w;c.height=h;surface.append(c);return c;}
function assert(ok,msg){if(!ok)throw Error(msg);}
async function videoTest(){
 const v=document.createElement('video');v.muted=true;v.playsInline=true;v.autoplay=true;v.loop=true;v.src='/video.mp4?run='+result.run;surface.append(v);
 const c=canvas(64,36),ctx=c.getContext('2d',{willReadFrequently:true});
 let count=0,last=-1,monotonic=true,nonblack=0,resumed=false,baseline=0,previousTime=-1,stopped=false;
 let ready=false,hidden=false,returned=false;
 document.addEventListener('visibilitychange',()=>{
  if(!ready)return;
  if(document.hidden)hidden=true;
  else if(hidden&&!returned){
   returned=true;
   result.return_frame=count;
   result.return_time=v.currentTime;
   result.return_ms=performance.now();
  }
 });
 result.frame_samples=[];result.frame_callback=('requestVideoFrameCallback' in v)?'requestVideoFrameCallback':'requestAnimationFrame';
 function sample(t,meta){if(stopped)return; const frame=meta?meta.presentedFrames:count+1;
 if(meta||v.currentTime!==previousTime){
  monotonic=monotonic&&frame>last;last=frame;previousTime=v.currentTime;count++;
  if(resumed&&count>baseline)result.pause_resume_recovered=true;
  ctx.drawImage(v,0,0,64,36);const p=ctx.getImageData(0,0,64,36).data;
  // Inspect the entire small frame, including centre and moving content.
  let n=0;for(let i=0;i<p.length;i+=4)if(p[i]+p[i+1]+p[i+2]>24)n++;
  nonblack=Math.max(nonblack,n);
  if(returned&&!document.hidden&&n>0&&v.currentTime!==result.return_time&&count>result.return_frame){
   result.tab_resume_recovered=true;
   if(!result.recovery_frame)result.recovery_frame={frame:count,media_time:v.currentTime,at_ms:performance.now(),non_black_pixels:n};
  }
  if(result.frame_samples.length<180)result.frame_samples.push({frame,media_time:v.currentTime,at_ms:t,non_black_pixels:n});
 }
 if(meta)v.requestVideoFrameCallback(sample);else requestAnimationFrame(t=>sample(t,null));
 }
 await limit(v.play(),6000,'video play');
 if(v.requestVideoFrameCallback)v.requestVideoFrameCallback(sample);else requestAnimationFrame(t=>sample(t,null));
 const start=performance.now();
 const recovery=(async()=>{await sleep(700);v.pause();result.pause_time=v.currentTime;await sleep(250);baseline=count;await limit(v.play(),4000,'video resume');resumed=true;})();
 while(count<24&&performance.now()-start<2500)await sleep(50);
 await recovery;
 const end=performance.now()+5000;while(!result.pause_resume_recovered&&performance.now()<end)await sleep(50);
 assert(result.pause_resume_recovered&&nonblack>0,'video not ready');
 ready=true;
 document.getElementById('status').textContent='Ready — switch to WebGL, then WebGPU, then return here';
 await fetch('/ready?run='+result.run+'&browser='+result.browser,{method:'POST'});
 while(!returned&&performance.now()-start<49000)await sleep(50);
 if(!returned){stopped=true;v.pause();throw Error('video tab did not return');}
 while(performance.now()-result.return_ms<3000)await sleep(50);
 stopped=true;
 const quality=v.getVideoPlaybackQuality?v.getVideoPlaybackQuality():null;
 Object.assign(result,{presented_frames:count,monotonic_frames:monotonic&&count>1,non_black_pixels:nonblack,
 totalVideoFrames:quality?quality.totalVideoFrames:null,droppedVideoFrames:quality?quality.droppedVideoFrames:null,
 playback_quality_available:!!quality,pause_resume_recovered:!!result.pause_resume_recovered,
 elapsed_ms:performance.now()-start,video_width:v.videoWidth,video_height:v.videoHeight});
 v.pause();assert(count>1&&result.monotonic_frames&&nonblack>0&&result.pause_resume_recovered&&result.tab_resume_recovered,'video validation failed');
}
async function webglTest(result){
 const c2=canvas(16,16),ctx=c2.getContext('2d');ctx.fillStyle='#2266cc';ctx.fillRect(0,0,16,16);
 const p=Array.from(ctx.getImageData(8,8,1,1).data);result.canvas_2d_pixel=p;result.canvas_2d_ok=p.join(',')==='34,102,204,255';assert(result.canvas_2d_ok,'Canvas 2D mismatch');
 const c=canvas(64,36),gl=c.getContext('webgl2',{preserveDrawingBuffer:true})||c.getContext('webgl',{preserveDrawingBuffer:true});assert(gl,'WebGL unavailable');
 result.webgl_version=gl.getParameter(gl.VERSION);assert(gl instanceof WebGL2RenderingContext,'WebGL2 unavailable');const ext=gl.getExtension('WEBGL_debug_renderer_info');
 result.vendor=gl.getParameter(ext?ext.UNMASKED_VENDOR_WEBGL:gl.VENDOR);result.renderer=gl.getParameter(ext?ext.UNMASKED_RENDERER_WEBGL:gl.RENDERER);result.unmasked_renderer_available=!!ext;
 function draw(i){const red=(i+1)/64;gl.clearColor(red,.25,.75,1);gl.clear(gl.COLOR_BUFFER_BIT);const p=new Uint8Array(4);gl.readPixels(0,0,1,1,gl.RGBA,gl.UNSIGNED_BYTE,p);assert(Math.abs(p[0]-Math.round(red*255))<=1&&Math.abs(p[2]-191)<=1,'WebGL pixel mismatch');return Array.from(p);}
 result.frames=[];let last=-1;
 for(let i=0;i<45;i++){const t=await new Promise(requestAnimationFrame);assert(t>last,'nonmonotonic animation timestamp');last=t;result.frames.push({sequence:i+1,at_ms:t,pixel:draw(i)});}
 result.monotonic_frames=true;
 const lose=gl.getExtension('WEBGL_lose_context');assert(lose,'WEBGL_lose_context unavailable');
 const lost=new Promise(r=>c.addEventListener('webglcontextlost',e=>{e.preventDefault();r();},{once:true}));
 const restored=new Promise(r=>c.addEventListener('webglcontextrestored',r,{once:true}));
 lose.loseContext();await limit(lost,4000,'context loss');await sleep(150);lose.restoreContext();await limit(restored,6000,'context restore');
 result.restored_pixel=draw(20);result.context_loss_recovered=true;
}
async function webgpuTest(result){
 result.supported=false;
 assert(navigator.gpu,'navigator.gpu unavailable');
 const adapter=await limit(navigator.gpu.requestAdapter(),4000,'requestAdapter');
 assert(adapter,'requestAdapter returned null');
 result.supported=true;
 const info=adapter.info||(adapter.requestAdapterInfo?await limit(adapter.requestAdapterInfo(),4000,'adapter info'):{});
 result.adapter_info={};for(const k of ['vendor','architecture','device','description'])result.adapter_info[k]=info[k]||'';
 async function compute(adapter){const d=await limit(adapter.requestDevice(),4000,'requestDevice');try{
 const b=d.createBuffer({size:16,usage:GPUBufferUsage.STORAGE|GPUBufferUsage.COPY_SRC});
 const read=d.createBuffer({size:16,usage:GPUBufferUsage.COPY_DST|GPUBufferUsage.MAP_READ});
 const module=d.createShaderModule({code:'@group(0) @binding(0) var<storage, read_write> out: array<u32>; @compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) { out[i] = (i + 1u) * 11u; }'});
 const pipeline=d.createComputePipeline({layout:'auto',compute:{module,entryPoint:'main'}});
 const group=d.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[{binding:0,resource:{buffer:b}}]});
 const enc=d.createCommandEncoder(),pass=enc.beginComputePass();pass.setPipeline(pipeline);pass.setBindGroup(0,group);pass.dispatchWorkgroups(1);pass.end();enc.copyBufferToBuffer(b,0,read,0,16);d.queue.submit([enc.finish()]);
 await limit(read.mapAsync(GPUMapMode.READ),4000,'mapAsync');const values=Array.from(new Uint32Array(read.getMappedRange()));read.unmap();assert(values.join(',')==='11,22,33,44','compute mismatch');return values;
 }finally{d.destroy();}}
 result.compute_values=await compute(adapter);
 const adapter2=await limit(navigator.gpu.requestAdapter(),4000,'recovery adapter');
 assert(adapter2,'recovery adapter unavailable');
 result.recovery_values=await compute(adapter2);result.device_recovery_ok=true;
}
async function runTest(){
 try{await limit(({video:videoTest,webgl:webglTest,webgpu:webgpuTest})[tab](result),55000,'tab test');result.ok=true;}
 catch(e){result.ok=false;result.error=String(e);if(tab==='webgpu'&&!result.supported)result.reason=String(e);}
 document.getElementById('status').textContent=JSON.stringify(result,null,2);
 for(let n=0;n<3;n++){try{const r=await fetch('/report',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(result)});if(r.ok)break;}catch(e){}await sleep(300);}
}
(async()=>{
 if(tab!=='graphics'){await runTest();return;}
 const reports=[];
 for(tab of ['webgl','webgpu']){
  result={tab,run:q.get('run'),browser:q.get('browser'),secure_context:isSecureContext,
   user_agent:navigator.userAgent,visibility_changes:0,visibility_events:[]};
  await runTest();
  reports.push(result);
 }
 document.getElementById('status').textContent='本轮完成，可以关闭\n'+JSON.stringify(reports,null,2);
})();
</script>'''


def check_video(path):
    found_avc = found_vp9 = False
    tail = b''
    with path.open('rb') as stream:
        while True:
            block = stream.read(1024 * 1024)
            if not block:
                break
            data = tail + block
            found_avc |= b'avc1' in data
            found_vp9 |= b'vp09' in data
            tail = data[-3:]
    if path.suffix.lower() != '.mp4' or not found_avc or found_vp9:
        raise ValueError('需要含 avc1 且不含 vp09 的本地 H.264 .mp4；已停止，未启动浏览器')


class Server(ThreadingHTTPServer):
    daemon_threads = True


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_HEAD(self):
        self.serve(True)

    def do_GET(self):
        self.serve(False)

    def serve(self, head):
        parsed = urlparse(self.path)
        query = parse_qs(parsed.query)
        if query.get('run') != [self.server.run_id]:
            self.send_error(404)
            return
        if parsed.path == '/video.mp4' and self.server.video is not None:
            size = self.server.video.stat().st_size
            start, end, partial = 0, size - 1, False
            value = self.headers.get('Range')
            if value:
                match = re.fullmatch(r'bytes=(\d*)-(\d*)', value.strip())
                try:
                    if not match or not any(match.groups()):
                        raise ValueError()
                    a, b = match.groups()
                    if a:
                        start = int(a)
                        end = min(int(b), size - 1) if b else size - 1
                    else:
                        length = int(b)
                        if length <= 0:
                            raise ValueError()
                        start = max(0, size - length)
                    if start >= size or start > end:
                        raise ValueError()
                    partial = True
                except ValueError:
                    self.send_response(416)
                    self.send_header('Content-Range', f'bytes */{size}')
                    self.send_header('Accept-Ranges', 'bytes')
                    self.send_header('Content-Length', '0')
                    self.end_headers()
                    return
            self.send_response(206 if partial else 200)
            self.send_header('Accept-Ranges', 'bytes')
            self.send_header('Content-Type', 'video/mp4')
            self.send_header('Content-Length', str(end - start + 1))
            if partial:
                self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
            self.end_headers()
            if not head:
                try:
                    with self.server.video.open('rb') as stream:
                        stream.seek(start)
                        remaining = end - start + 1
                        while remaining:
                            data = stream.read(min(65536, remaining))
                            if not data:
                                break
                            self.wfile.write(data)
                            remaining -= len(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass
            return
        tab = parsed.path.removeprefix('/tab_')
        if self.server.video is None:
            if parsed.path != '/graphics' or query.get('browser') != ['safari']:
                self.send_error(404)
                return
            tab = 'graphics'
        elif parsed.path not in ('/tab_video', '/tab_webgl', '/tab_webgpu'):
            self.send_error(404)
            return
        body = PAGE.replace('__TAB__', tab).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        if not head:
            self.wfile.write(body)

    def do_POST(self):
        parsed = urlparse(self.path)
        if parsed.path == '/ready' and self.server.video is not None:
            query = parse_qs(parsed.query)
            browser = query.get('browser', [''])[0]
            if query.get('run') != [self.server.run_id] or browser not in ('safari', 'chrome'):
                self.send_error(404)
                return
            with self.server.lock:
                self.server.ready.add(browser)
            self.send_response(204)
            self.end_headers()
            return
        if self.path != '/report':
            self.send_error(404)
            return
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if not 0 < length <= 262144:
                raise ValueError('invalid report length')
            report = json.loads(self.rfile.read(length))
            key = (report['browser'], report['tab'])
            if report['run'] != self.server.run_id or key[0] not in ('safari', 'chrome') or key[1] not in ('video', 'webgl', 'webgpu'):
                raise ValueError('invalid report identity')
            if self.server.video is None and key not in (('safari', 'webgl'), ('safari', 'webgpu')):
                raise ValueError('unexpected graphics report')
            with self.server.lock:
                self.server.reports.setdefault(key, report)
            self.send_response(204)
            self.end_headers()
        except (ValueError, KeyError, TypeError):
            self.send_error(400)


def gpu_reports():
    with os.scandir('/Library/Logs/DiagnosticReports') as entries:
        return {entry.name for entry in entries if entry.name.endswith('.gpuRestart')}


class Chrome:
    """Only the fresh profile receives commands, over inherited descriptors 3 and 4."""
    def __init__(self, app, deadline):
        self.deadline = deadline
        self.profile = tempfile.mkdtemp(prefix='ws03-chrome-')
        self.pending = b''
        self.sequence = 0
        executable = str(app / 'Contents/MacOS/Google Chrome')
        argv = [executable, '--user-data-dir='+self.profile, '--remote-debugging-pipe',
                '--no-first-run', '--no-default-browser-check', '--disable-sync',
                '--disable-background-networking', '--use-mock-keychain', 'about:blank']
        descriptors = []
        try:
            for _ in range(2):
                pipe = os.pipe()
                try:
                    for fd in pipe:
                        descriptors.append(fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, 5))
                finally:
                    for fd in pipe:
                        os.close(fd)
            incoming, self.writer, self.reader, outgoing = descriptors
            actions = [(os.POSIX_SPAWN_DUP2, incoming, 3), (os.POSIX_SPAWN_DUP2, outgoing, 4),
                       (os.POSIX_SPAWN_OPEN, 1, os.devnull, os.O_WRONLY, 0),
                       (os.POSIX_SPAWN_OPEN, 2, os.devnull, os.O_WRONLY, 0)]
            self.pid = os.posix_spawn(executable, argv, os.environ, file_actions=actions)
        except Exception:
            for fd in descriptors:
                os.close(fd)
            shutil.rmtree(self.profile)
            raise
        os.close(incoming)
        os.close(outgoing)

    def command(self, method, **params):
        self.sequence += 1
        message = dict(id=self.sequence, method=method, params=params)
        os.write(self.writer, json.dumps(message).encode()+b'\0')
        while time.monotonic() < self.deadline:
            if b'\0' not in self.pending:
                if not select.select([self.reader], [], [], max(0, self.deadline-time.monotonic()))[0]:
                    break
                chunk = os.read(self.reader, 65536)
                if not chunk:
                    raise RuntimeError('Chrome closed its pipe')
                self.pending += chunk
                continue
            raw, self.pending = self.pending.split(b'\0', 1)
            response = json.loads(raw)
            if response.get('id') == self.sequence:
                if 'error' in response:
                    raise RuntimeError(method+' failed')
                return response['result']
        raise TimeoutError(method)

    def close(self):
        try:
            os.write(self.writer, b'{"id":0,"method":"Browser.close"}\0')
        except BrokenPipeError:
            pass
        os.close(self.writer)
        os.close(self.reader)
        deadline = time.monotonic()+8
        while not os.waitpid(self.pid, os.WNOHANG)[0]:
            if time.monotonic() >= deadline:
                raise RuntimeError('Chrome still running, profile retained: '+self.profile)
            time.sleep(.1)
        shutil.rmtree(self.profile)


def video_recovered(video):
    if not video:
        return False
    frame = video.get('recovery_frame') or {}
    events = video.get('visibility_events', [])
    switched = any(a['state']=='hidden' and b['state']=='visible'
                   for a, b in zip(events, events[1:]))
    return (switched and video.get('pause_resume_recovered') and video.get('monotonic_frames')
            and video.get('tab_resume_recovered') and frame.get('frame', 0) > video.get('return_frame', 0)
            and frame.get('at_ms', 0) >= video.get('return_ms', 0)
            and 'return_time' in video and 'media_time' in frame
            and frame['media_time'] != video['return_time']
            and frame.get('non_black_pixels', 0) > 0)


def run_browser(server, browser, args, before):
    base = f'http://127.0.0.1:{server.server_port}'
    tabs = ('webgl', 'webgpu') if args.graphics_only else ('video', 'webgl', 'webgpu')
    urls = {tab: f'{base}/tab_{tab}?run={server.run_id}&browser={browser}' for tab in tabs}
    record = {'browser': browser, 'errors': []}
    started = time.monotonic()
    deadline = started + args.timeout
    chrome = None

    def wait_for(tab):
        while time.monotonic() < deadline:
            if gpu_reports() != before:
                raise RuntimeError('gpuRestart changed')
            with server.lock:
                if tab is None and browser in server.ready:
                    return
                if tab and (browser, tab) in server.reports:
                    return
                if tab is None and (browser, 'video') in server.reports:
                    raise RuntimeError('video failed before switch')
            time.sleep(.1)
        raise TimeoutError(tab or 'video readiness')

    try:
        if args.graphics_only:
            status = subprocess.run(['/usr/bin/pgrep', '-x', 'Safari'], capture_output=True, timeout=3)
            if status.returncode != 1 or status.stderr:
                raise RuntimeError('Safari running or process state unknown')
            url = f'{base}/graphics?run={server.run_id}&browser=safari'
            subprocess.run(['/usr/bin/open', '-a', 'Safari', url], check=True, timeout=15)
        elif browser == 'safari':
            print('Open in a new private Safari window. Wait for Ready, open each graphics URL in a new tab, then return to video.', flush=True)
            print(*urls.values(), sep='\n', flush=True)
        else:
            chrome = Chrome(args.chrome_app, deadline)
            video = chrome.command('Target.createTarget', url=urls['video'])['targetId']
            wait_for(None)
            for tab in tabs[1:]:
                target = chrome.command('Target.createTarget', url=urls[tab])['targetId']
                chrome.command('Target.activateTarget', targetId=target)
                wait_for(tab)
            chrome.command('Target.activateTarget', targetId=video)
        for tab in tabs:
            wait_for(tab)
    except Exception as exc:
        record['errors'].append(str(exc))
    finally:
        if chrome:
            try:
                chrome.close()
            except Exception as exc:
                record['errors'].append('cleanup: '+str(exc))
    with server.lock:
        record['tabs'] = {tab: server.reports.get((browser, tab)) for tab in tabs}
    record['elapsed_s'] = round(time.monotonic()-started, 3)
    if not args.graphics_only:
        record['video_recovered'] = bool(video_recovered(record['tabs']['video']))
    record['passed'] = passes(record, args.graphics_only)
    return record


def passes(record, graphics_only=False):
    gpu = record['tabs'].get('webgpu') or {}
    gl = record['tabs'].get('webgl') or {}
    return (gl.get('context_loss_recovered') is True and len(gl.get('frames', [])) == 45
            and gpu.get('supported') is True and gpu.get('device_recovery_ok') is True
            and gpu.get('compute_values') == gpu.get('recovery_values') == [11, 22, 33, 44]
            and not record['errors'] and (graphics_only or video_recovered(record['tabs'].get('video')))
            and all(r and r.get('ok') for r in record['tabs'].values()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--browser', choices=('safari', 'chrome', 'both'), default='chrome')
    parser.add_argument('--graphics-only', action='store_true',
                        help='one new Safari page for WebGL2 and WebGPU only, requires Safari stopped')
    user_chrome = Path.home() / 'Applications/Google Chrome.app'
    parser.add_argument('--chrome-app', type=Path,
                        default=user_chrome if user_chrome.is_dir() else Path('/Applications/Google Chrome.app'))
    parser.add_argument('--video', type=Path, help='local H.264 MP4; avc1 required, vp09 forbidden')
    parser.add_argument('--out', type=Path, default=Path('ws03_browser_acceptance.json'))
    parser.add_argument('--timeout', type=float, default=75, help='seconds per browser (default: 75)')
    args = parser.parse_args()
    if args.graphics_only and args.browser != 'safari':
        parser.error('--graphics-only requires --browser safari')
    if args.graphics_only and args.video:
        parser.error('--graphics-only does not use video')
    if not args.graphics_only and not args.video:
        parser.error('--video is required for browser acceptance')
    if args.video:
        args.video = args.video.expanduser().resolve()
    args.chrome_app = args.chrome_app.expanduser().resolve()
    args.out = args.out.expanduser().absolute()
    if args.out.exists() or args.out.is_symlink():
        parser.error('choose a new output file')
    if not (0 < args.timeout < float('inf')):
        parser.error('--timeout must be positive')
    if args.video and args.out.resolve() == args.video:
        parser.error('--out must not overwrite --video')
    try:
        if args.video:
            check_video(args.video)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    before = gpu_reports()
    server = Server(('127.0.0.1', 0), Handler)
    server.video, server.run_id = args.video, uuid.uuid4().hex
    server.lock, server.reports, server.ready = threading.Lock(), {}, set()
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    report = {'graphics_only': args.graphics_only, 'run': server.run_id,
              'video': 'local-h264' if args.video else None,
              'gpu_reports_before': len(before), 'browsers': []}
    try:
        for browser in (('safari', 'chrome') if args.browser == 'both' else (args.browser,)):
            print(f'Running {browser} WS-03...', flush=True)
            if gpu_reports() != before:
                break
            report['browsers'].append(run_browser(server, browser, args, before))
    finally:
        server.shutdown()
        server.server_close()
    after = gpu_reports()
    report.update(gpu_reports_after=len(after), gpu_reports_delta=len(after)-len(before),
                  new_gpu_reports=len(after-before), removed_gpu_reports=len(before-after))
    report['passed'] = (before == after and len(report['browsers']) == (2 if args.browser == 'both' else 1)
                        and all(b['passed'] for b in report['browsers']))
    report['webgpu_gaps'] = [b['browser'] for b in report['browsers'] if not (b['tabs'].get('webgpu') or {}).get('supported')]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open('x', encoding='utf-8') as output:
        json.dump(report, output, ensure_ascii=False, indent=2)
        output.write('\n')
    print(json.dumps({'passed': report['passed'], 'gpu_reports_delta': report['gpu_reports_delta'], 'webgpu_gaps': report['webgpu_gaps'], 'out': str(args.out)}, ensure_ascii=False))
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())
