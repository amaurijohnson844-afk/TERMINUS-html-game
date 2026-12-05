/* TERMINUS online ranked server — Node + Express + WebSocket */
const path = require('path');
const http = require('http');
const express = require('express');
const { WebSocketServer } = require('ws');

const app = express();
const PORT = process.env.PORT || 3000;
const ROOT = __dirname;
app.use(express.static(ROOT, { maxAge: '1h', setHeaders(res, file){
  if(file.endsWith('index.html')) res.setHeader('Cache-Control', 'no-cache');
}}));
app.get('/healthz', (req, res) => res.json({ ok:true, online: [...clients.values()].filter(c => c.hello).length, queue: queue.length }));
app.get('*', (req, res) => res.sendFile(path.join(ROOT, 'index.html')));

const server = http.createServer(app);
const wss = new WebSocketServer({ server, path:'/ws' });
const clients = new Map();
const queue = [];
const rooms = new Map();
let nextId = 1;

function send(ws, obj){ try{ if(ws.readyState === 1) ws.send(JSON.stringify(obj)); }catch(e){} }
function count(){ return [...clients.values()].filter(c => c.hello).length; }
function broadcastCount(){
  const n = count();
  for(const c of clients.values()) send(c.ws, { t:'count', n });
}
function unqueue(ws){
  for(let i = queue.length - 1; i >= 0; i--) if(queue[i].ws === ws) queue.splice(i, 1);
}
function leaveRoom(ws, reason){
  const c = clients.get(ws);
  if(!c || !c.room) return;
  const room = rooms.get(c.room);
  if(!room) { c.room = null; return; }
  const other = room.players.find(p => p.ws !== ws);
  c.room = null;
  if(other && other.ws.readyState === 1 && !room.done){
    room.done = true;
    send(other.ws, { t:'verdict', win:true, delta:150, oppAcc:0, oppTime:0, oppName:c.name || 'Opponent', oppElo:c.elo || 0, reason: reason || 'opponent_left' });
    other.room = null;
  }
  rooms.delete(room.id);
}
function pair(){
  while(queue.length >= 2){
    const a = queue.shift();
    const b = queue.shift();
    if(!a || !b) break;
    if(a.ws.readyState !== 1){ if(b.ws.readyState === 1) queue.unshift(b); continue; }
    if(b.ws.readyState !== 1){ if(a.ws.readyState === 1) queue.unshift(a); continue; }
    const ac = clients.get(a.ws), bc = clients.get(b.ws);
    if(!ac || !bc){ if(a.ws.readyState === 1) queue.unshift(a); continue; }
    const id = 'm' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
    const levelIndex = Math.floor(Math.random() * 20);
    const room = { id, players:[{ ws:a.ws, name:ac.name, elo:ac.elo, result:null }, { ws:b.ws, name:bc.name, elo:bc.elo, result:null }], done:false, timer:null, levelIndex };
    rooms.set(id, room);
    ac.room = id; bc.room = id;
    send(a.ws, { t:'match', matchId:id, levelIndex, opp:{ name:bc.name, elo:bc.elo } });
    send(b.ws, { t:'match', matchId:id, levelIndex, opp:{ name:ac.name, elo:ac.elo } });
    console.log('[match]', ac.name, 'vs', bc.name, 'level', levelIndex);
  }
}
function judge(room){
  const [a, b] = room.players;
  if(!a.result || !b.result) return;
  room.done = true;
  clearTimeout(room.timer);
  let aw, bw;
  if(!!a.result.cleared !== !!b.result.cleared){ aw = !!a.result.cleared; bw = !aw; }
  else if(Math.abs((a.result.acc || 0) - (b.result.acc || 0)) > 0.0005){ aw = (a.result.acc || 0) > (b.result.acc || 0); bw = !aw; }
  else { aw = (a.result.time || 1e9) < (b.result.time || 1e9); bw = !aw; }
  const verdict = (p, opp, win) => send(p.ws, { t:'verdict', win, delta: win ? 150 : -100, oppAcc:opp.result ? opp.result.acc : 0, oppTime:opp.result ? opp.result.time : 0, oppName:opp.name, oppElo:opp.elo });
  verdict(a, b, aw); verdict(b, a, bw);
  console.log('[verdict]', a.name, aw ? 'beat' : 'lost to', b.name);
  setTimeout(() => {
    const ca = clients.get(a.ws), cb = clients.get(b.ws);
    if(ca) ca.room = null; if(cb) cb.room = null;
    rooms.delete(room.id);
  }, 5000);
}

wss.on('connection', ws => {
  const c = { ws, name:'Player', elo:0, hello:false, room:null };
  clients.set(ws, c);
  ws.on('message', raw => {
    let m; try{ m = JSON.parse(raw.toString()); }catch(e){ return; }
    if(m.t === 'hello'){
      c.name = String(m.name || 'Player').slice(0, 24).replace(/[<>&]/g, '');
      c.elo = Math.max(0, Math.min(100000, parseInt(m.elo, 10) || 0));
      c.hello = true; broadcastCount();
      return;
    }
    if(m.t === 'queue'){
      if(!c.hello){ send(ws, { t:'error', msg:'HELLO REQUIRED' }); return; }
      if(c.room) return;
      unqueue(ws);
      queue.push(c);
      send(ws, { t:'queued' });
      broadcastCount();
      pair();
      return;
    }
    if(m.t === 'cancel'){ unqueue(ws); return; }
    if(m.t === 'result'){
      const room = rooms.get(String(m.matchId || ''));
      if(!room || room.done) return;
      const p = room.players.find(x => x.ws === ws);
      if(!p || p.result) return;
      p.result = { acc: Math.max(0, Math.min(1, Number(m.acc) || 0)), time: Math.max(0, Number(m.time) || 0), cleared: !!m.cleared };
      if(room.players.every(x => x.result)) judge(room);
      else {
        clearTimeout(room.timer);
        room.timer = setTimeout(() => {
          const other = room.players.find(x => x.ws !== ws);
          if(other && !other.result && !room.done){
            other.result = { acc:0, time:0, cleared:false };
            judge(room);
          }
        }, 90000);
      }
    }
  });
  ws.on('close', () => { unqueue(ws); leaveRoom(ws, 'opponent_disconnected'); clients.delete(ws); broadcastCount(); });
  ws.on('error', () => {});
});

setInterval(broadcastCount, 10000);
server.listen(PORT, () => console.log('TERMINUS online ranked on :' + PORT));
