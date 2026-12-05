# TERMINUS — Online Ranked Deployment

This folder is a complete Node web service. The game page and the ranked matchmaking server run together, so ranked opponents are real players on the live site.

## What is included

- `index.html` — the full TERMINUS game with online ranked, the events banner removed, and the fixed FX Studio editor with stretchable key and background clips.
- `server.js` — Express static server plus the `/ws` WebSocket matchmaking server.
- `package.json` — installs `express` and `ws`, starts with `npm start`.
- `render.yaml` — Render blueprint for a Node web service.
- `.gitignore`

## Deploy on Render

Important: Render must run this as a Web Service, not a Static Site. A static site cannot host the `/ws` WebSocket that makes ranked online.

1. Put these files in the root of the GitHub repository connected to Render: `index.html`, `server.js`, `package.json`, `render.yaml`, `.gitignore`.
2. In Render, create a new Web Service from that repository, or convert the existing game to a Web Service by creating a new service from the same repo.
3. Use these settings if Render does not read `render.yaml` automatically:
   - Runtime: Node
   - Build Command: `npm install`
   - Start Command: `npm start`
   - Health Check Path: `/healthz`
4. Deploy. Open the service URL and confirm the bottom-right status says ONLINE.
5. Open the site in two browsers or two devices, sign in with different game accounts, and press FIND MATCH in both. Both should receive the same level and play each other.

If the existing Render site is a Static Site, it will keep serving the old page and ranked will not connect. The new Web Service URL is the live game.

## Local test

```bash
npm install
npm start
```

Then open `http://localhost:3000`. The health check is `http://localhost:3000/healthz`.

## Ranked rules

- Win: +150 ELO. Loss: -100 ELO. ELO is clamped from 0 to 100,000.
- Both players get the same level.
- The player who clears the level wins. If both clear it, higher accuracy wins. If accuracy is tied, faster time wins.
- Disconnecting during a match counts as a forfeit.
