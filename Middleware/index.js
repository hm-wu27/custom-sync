const express = require('express');
const bodyParser = require('body-parser');
const fileSystem = require('./fileSystem');
const path = require('path');

const app = express();
const PORT = process.env.SYNC_PORT || 8080;

// MEDIUM FIX #1: Mutex for concurrent request protection
let pushLock = false;
const pushQueue = [];

async function acquirePushLock() {
    return new Promise((resolve) => {
        if (!pushLock) {
            pushLock = true;
            resolve();
        } else {
            pushQueue.push(resolve);
        }
    });
}

function releasePushLock() {
    if (pushQueue.length > 0) {
        const next = pushQueue.shift();
        next();
    } else {
        pushLock = false;
    }
}

// HIGH FIX #5: API key authentication middleware
const API_KEY = process.env.SYNC_API_KEY || 'custom-sync-dev-key';

function authenticateApiKey(req, res, next) {
    // Allow health check without auth
    if (req.path === '/health') {
        return next();
    }

    const providedKey = req.headers['x-api-key'];
    if (!providedKey || providedKey !== API_KEY) {
        console.warn(`Unauthorized request from ${req.ip} to ${req.path}`);
        return res.status(401).json({ error: 'Unauthorized: Invalid or missing API key' });
    }
    next();
}

app.use(bodyParser.json({ limit: '50mb' }));
app.use(authenticateApiKey);

// Health check endpoint (excluded from auth)
app.get('/health', (req, res) => {
    res.json({ status: 'ok', timestamp: new Date().toISOString() });
});

// GET /poll - Returns changes since last poll
app.get('/poll', (req, res) => {
    const placeId = req.query.placeId;
    if (!placeId) {
        return res.json([]);
    }
    const changes = fileSystem.getChanges(placeId);
    res.json(changes);
});

// MEDIUM FIX #4: Payload validation helper
function validatePushPayload(data) {
    if (!data || typeof data !== 'object') {
        return { valid: false, error: 'Invalid payload: expected object' };
    }
    if (!data.Roots || !Array.isArray(data.Roots)) {
        return { valid: false, error: 'Invalid payload: missing or invalid Roots array' };
    }
    if (!data.ProjectName || typeof data.ProjectName !== 'string') {
        return { valid: false, error: 'Invalid payload: missing or invalid ProjectName' };
    }
    if (data.PlaceId === undefined || data.PlaceId === null) {
        return { valid: false, error: 'Invalid payload: missing PlaceId' };
    }
    // Validate Roots structure (basic check)
    for (let i = 0; i < data.Roots.length; i++) {
        const root = data.Roots[i];
        if (!root || typeof root !== 'object' || !root.Name || !root.Type) {
            return { valid: false, error: `Invalid payload: Roots[${i}] missing required fields (Name, Type)` };
        }
    }
    return { valid: true };
}

// POST /push - Initial sync from Studio to Disk
app.post('/push', async (req, res) => {
    const data = req.body;

    // MEDIUM FIX #4: Validate payload before processing
    const validation = validatePushPayload(data);
    if (!validation.valid) {
        console.error('Push rejected:', validation.error);
        return res.status(400).send(validation.error);
    }

    // MEDIUM FIX #1: Acquire lock to prevent concurrent writes
    await acquirePushLock();
    console.log(`Received initial sync data for ${data.ProjectName} (${data.PlaceId})...`);

    try {
        await fileSystem.initialSync(data);
        res.sendStatus(200);
    } catch (err) {
        console.error(err);
        res.status(500).send(err.message);
    } finally {
        releasePushLock();
    }
});

let server = null;

// LOW FIX #9: Graceful shutdown handler
function gracefulShutdown(signal) {
    console.log(`\n${signal} received. Shutting down gracefully...`);

    // Close the file watcher
    fileSystem.closeWatcher();

    // Close the HTTP server
    if (server) {
        server.close(() => {
            console.log('HTTP server closed.');
            process.exit(0);
        });

        // Force exit after 5 seconds if graceful shutdown fails
        setTimeout(() => {
            console.error('Forcefully shutting down after timeout.');
            process.exit(1);
        }, 5000);
    } else {
        process.exit(0);
    }
}

process.on('SIGINT', () => gracefulShutdown('SIGINT'));
process.on('SIGTERM', () => gracefulShutdown('SIGTERM'));

server = app.listen(PORT, () => {
    console.log(`Middleware running on http://localhost:${PORT}`);
    fileSystem.startWatcher(path.join(__dirname, '../GameSrc'));
});
