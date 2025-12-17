const chokidar = require('chokidar');
const fs = require('fs-extra');
const path = require('path');

let watcher = null;
let rootDir = '';

// Store changes per PlaceId: { [placeId]: [{ change, timestamp }...] }
const changesMap = {};

// HIGH FIX #6: Limits to prevent unbounded queue growth
const MAX_CHANGES_PER_PROJECT = 1000;
const MAX_CHANGE_AGE_MS = 5 * 60 * 1000; // 5 minutes

// Prune old changes and enforce size limits
function pruneChanges(placeId) {
    if (!changesMap[placeId]) return;

    const now = Date.now();

    // Remove changes older than MAX_CHANGE_AGE_MS
    changesMap[placeId] = changesMap[placeId].filter(
        entry => (now - entry.timestamp) < MAX_CHANGE_AGE_MS
    );

    // Enforce size limit - drop oldest if over limit
    while (changesMap[placeId].length > MAX_CHANGES_PER_PROJECT) {
        changesMap[placeId].shift();
    }
}

// CRITICAL FIX: Mutex flag to prevent watcher from queueing changes during initial sync
let isSyncing = false;
// Set of PlaceIds currently being synced (for multi-project support)
const syncingPlaceIds = new Set();

function startWatcher(targetDir) {
    if (watcher) return;

    rootDir = targetDir;
    // Ensure directory exists
    fs.ensureDirSync(rootDir);

    watcher = chokidar.watch(rootDir, {
        persistent: true,
        ignoreInitial: true,
        awaitWriteFinish: {
            stabilityThreshold: 100,
            pollInterval: 100
        }
    });

    watcher.on('add', (filePath) => handleFileChange('add', filePath));
    watcher.on('change', (filePath) => handleFileChange('change', filePath));
    watcher.on('unlink', (filePath) => handleFileChange('delete', filePath));
    watcher.on('addDir', (dirPath) => handleDirChange('directory', dirPath));
    watcher.on('unlinkDir', (dirPath) => handleDirChange('delete', dirPath));

    console.log(`Watching for changes in ${rootDir}`);
}

// LOW FIX #9: Graceful shutdown - close watcher
function closeWatcher() {
    if (watcher) {
        watcher.close();
        watcher = null;
        console.log('File watcher closed.');
    }
}

function getPlaceIdFromPath(filePath) {
    const rel = path.relative(rootDir, filePath);
    if (rel.startsWith('..')) return null; // Outside root

    const parts = rel.split(path.sep);
    if (parts.length < 2) return null; // Must be inside a project folder

    const projectDir = parts[0];
    const lastUnderscore = projectDir.lastIndexOf('_');
    if (lastUnderscore === -1) return null;

    return projectDir.substring(lastUnderscore + 1); // Return ID as string
}

function getRelativePathInProject(filePath) {
    const rel = path.relative(rootDir, filePath);
    const parts = rel.split(path.sep);
    // Join with forward slashes for Roblox compatibility
    return parts.slice(1).join('/');
}

function handleFileChange(type, filePath) {
    const placeId = getPlaceIdFromPath(filePath);
    if (!placeId) return;

    // CRITICAL FIX: Ignore changes during initial sync to prevent feedback loop
    if (isSyncing || syncingPlaceIds.has(placeId)) return;

    if (!changesMap[placeId]) changesMap[placeId] = [];

    const relativePath = getRelativePathInProject(filePath);
    const ext = path.extname(filePath);
    const name = path.basename(filePath, ext);

    // Ignore dotfiles and meta files (handled with their parent script)
    if (name.startsWith('.') || name.endsWith('.meta')) return;

    // Prune before adding new changes
    pruneChanges(placeId);

    if (type === 'delete') {
        changesMap[placeId].push({ type: 'delete', path: relativePath, timestamp: Date.now() });
        return;
    }

    if (ext === '.json' && name === 'class') {
        try {
            const content = fs.readJsonSync(filePath);
            changesMap[placeId].push({
                type: 'class',
                path: path.dirname(relativePath), // Parent folder path
                className: content.className,
                timestamp: Date.now()
            });
        } catch (err) {
            console.error(`Error reading class.json at ${filePath}:`, err);
        }
    } else if (ext === '.luau') {
        // LOW FIX #6: Standardize on .luau only
        try {
            const content = fs.readFileSync(filePath, 'utf8');

            // LOW FIX #7: Check for companion .meta.json file
            const metaPath = filePath.replace(/\.luau$/, '.meta.json');
            let metadata = null;
            if (fs.existsSync(metaPath)) {
                try {
                    metadata = fs.readJsonSync(metaPath);
                } catch (metaErr) {
                    console.error(`Error reading meta file at ${metaPath}:`, metaErr);
                }
            }

            changesMap[placeId].push({
                type: 'script',
                path: relativePath,
                content: content,
                metadata: metadata, // LOW FIX #7: Include metadata if present
                timestamp: Date.now()
            });
        } catch (err) {
            console.error(`Error reading script at ${filePath}:`, err);
        }
    }
}

function handleDirChange(type, dirPath) {
    const placeId = getPlaceIdFromPath(dirPath);
    if (!placeId) return;

    // CRITICAL FIX: Ignore changes during initial sync to prevent feedback loop
    if (isSyncing || syncingPlaceIds.has(placeId)) return;

    if (!changesMap[placeId]) changesMap[placeId] = [];

    // Prune before adding new changes
    pruneChanges(placeId);

    const relativePath = getRelativePathInProject(dirPath);
    if (type === 'delete') {
        changesMap[placeId].push({ type: 'delete', path: relativePath, timestamp: Date.now() });
    } else {
        changesMap[placeId].push({ type: 'directory', path: relativePath, timestamp: Date.now() });
    }
}

function getChanges(placeId) {
    const id = String(placeId);
    if (!changesMap[id]) return [];

    // Prune old changes before returning
    pruneChanges(id);

    // Extract changes without timestamp for the response
    const currentChanges = changesMap[id].map(entry => {
        const { timestamp, ...change } = entry;
        return change;
    });
    changesMap[id] = [];
    return currentChanges;
}

// Compute a simple hash for content comparison
function computeContentHash(content) {
    if (!content) return 'empty';
    let hash = 0;
    for (let i = 0; i < content.length; i++) {
        const char = content.charCodeAt(i);
        hash = ((hash << 5) - hash) + char;
        hash = hash & hash; // Convert to 32bit integer
    }
    return hash.toString() + '_' + content.length;
}

// payload: { Roots, ProjectName, PlaceId }
async function initialSync(payload) {
    if (!rootDir) {
        // Should be set by startWatcher in index.js, but if not:
        throw new Error("Watcher not started, rootDir unknown.");
    }

    const { Roots, ProjectName, PlaceId } = payload;
    const placeIdStr = String(PlaceId);

    // CRITICAL FIX: Set sync flags to prevent watcher from queueing changes
    isSyncing = true;
    syncingPlaceIds.add(placeIdStr);

    // Stats for logging
    let stats = { created: 0, updated: 0, unchanged: 0, deleted: 0 };

    try {
        // Create folder name: SafeName_PlaceId
        // Remove invalid chars for Windows folder
        const safeName = ProjectName.replace(/[<>:"/\\|?*]/g, '');
        const desiredDirName = `${safeName}_${PlaceId}`;
        let projectPath = path.join(rootDir, desiredDirName);

        // FIX: Check for existing folder with same PlaceId (handles Place1 vs real name issue)
        // Look for any folder ending with _PlaceId
        const existingDirs = await fs.readdir(rootDir).catch(() => []);
        const placeIdSuffix = `_${PlaceId}`;
        let existingFolder = null;

        for (const dir of existingDirs) {
            if (dir.endsWith(placeIdSuffix)) {
                existingFolder = dir;
                break;
            }
        }

        if (existingFolder && existingFolder !== desiredDirName) {
            // Existing folder found with different name prefix
            // Rename it to the new name (prefer real place name over "Place1")
            const existingPath = path.join(rootDir, existingFolder);

            // Check if new name is "better" (not a placeholder like Place1, Place2, etc.)
            const existingIsPlaceholder = /^Place\d+_/.test(existingFolder);
            const desiredIsPlaceholder = /^Place\d+_/.test(desiredDirName);

            if (existingIsPlaceholder && !desiredIsPlaceholder) {
                // Rename from placeholder to real name
                try {
                    await fs.rename(existingPath, projectPath);
                    console.log(`Renamed project folder: ${existingFolder} -> ${desiredDirName}`);
                } catch (renameErr) {
                    console.error(`Failed to rename folder, using existing: ${renameErr.message}`);
                    projectPath = existingPath;
                }
            } else {
                // Keep existing folder name (don't rename real name to placeholder)
                projectPath = existingPath;
                console.log(`Using existing project folder: ${existingFolder}`);
            }
        } else if (existingFolder) {
            // Exact match, use it
            projectPath = path.join(rootDir, existingFolder);
        }

        // DIFFERENTIAL SYNC: Only wipe directory for full sync if it doesn't exist yet
        // For existing directories, we'll use differential updates
        const projectExists = await fs.pathExists(projectPath);
        const isFullSync = payload.SyncMode !== 'Incremental';

        // Track all paths we process for orphan cleanup (only in full sync mode)
        const processedPaths = new Set();

        // RENAME FIX: Process deletes first (for renamed/moved scripts)
        if (payload.Deletes && Array.isArray(payload.Deletes)) {
            for (const deletePath of payload.Deletes) {
                // deletePath is relative to service (e.g., "ServerScriptService/OldScriptName")
                // We need to find and delete all matching script files
                const fullDeletePath = path.join(projectPath, deletePath);

                // Try to delete with each possible extension (flat script files)
                const extensions = ['.server.luau', '.client.luau', '.luau'];
                for (const ext of extensions) {
                    const pathWithExt = fullDeletePath + ext;
                    try {
                        if (await fs.pathExists(pathWithExt)) {
                            await fs.remove(pathWithExt);
                            stats.deleted++;
                            console.log(`Deleted old file (rename): ${pathWithExt}`);

                            // Also try to remove .meta.json file if it exists
                            const metaPath = pathWithExt.replace(/\.luau$/, '.meta.json');
                            if (await fs.pathExists(metaPath)) {
                                await fs.remove(metaPath);
                            }
                        }
                    } catch (err) {
                        console.error(`Error deleting old file ${pathWithExt}:`, err);
                    }
                }

                // NESTED SCRIPTS: Also check if this is a ScriptContainer (folder with init file)
                // If the path exists as a directory with an init file, delete the whole folder
                try {
                    if (await fs.pathExists(fullDeletePath)) {
                        const stat = await fs.stat(fullDeletePath);
                        if (stat.isDirectory()) {
                            // Check for init files
                            const initFiles = ['init.server.luau', 'init.client.luau', 'init.luau'];
                            let hasInitFile = false;
                            for (const initFile of initFiles) {
                                if (await fs.pathExists(path.join(fullDeletePath, initFile))) {
                                    hasInitFile = true;
                                    break;
                                }
                            }

                            if (hasInitFile) {
                                await fs.remove(fullDeletePath);
                                stats.deleted++;
                                console.log(`Deleted old ScriptContainer folder (rename): ${fullDeletePath}`);
                            }
                        }
                    }
                } catch (err) {
                    console.error(`Error checking/deleting ScriptContainer at ${fullDeletePath}:`, err);
                }
            }
        }

        // DIFFERENTIAL processNode - only write if content changed
        // Supports ScriptContainer type for nested scripts (init file convention)
        async function processNode(node, currentPath) {
            const fullPath = path.join(currentPath, node.Name);

            if (node.Type === "Script") {
                // LOW FIX #6: Standardize on .luau extension only
                const ext = node.Class == "LocalScript" ? ".client.luau" : (node.Class == "ModuleScript" ? ".luau" : ".server.luau");
                const scriptPath = fullPath + ext;
                const newContent = node.Source || "";

                // Track this path for orphan cleanup
                processedPaths.add(scriptPath);

                // Check if file exists and content is the same
                let needsUpdate = true;
                if (await fs.pathExists(scriptPath)) {
                    try {
                        const existingContent = await fs.readFile(scriptPath, 'utf8');
                        if (existingContent === newContent) {
                            needsUpdate = false;
                            stats.unchanged++;
                        }
                    } catch (err) {
                        // If read fails, we'll write anyway
                    }
                }

                if (needsUpdate) {
                    const existed = await fs.pathExists(scriptPath);
                    await fs.outputFile(scriptPath, newContent);
                    if (existed) {
                        stats.updated++;
                    } else {
                        stats.created++;
                    }
                }

                // LOW FIX #7: Write metadata file if script has non-default properties
                const hasMetadata = node.Enabled === false ||
                    node.RunContext !== undefined ||
                    (node.Attributes && Object.keys(node.Attributes).length > 0);

                const metaPath = fullPath + '.meta.json';
                processedPaths.add(metaPath);

                if (hasMetadata) {
                    const metadata = {};
                    if (node.Enabled === false) metadata.Enabled = false;
                    if (node.RunContext !== undefined) metadata.RunContext = node.RunContext;
                    if (node.Attributes && Object.keys(node.Attributes).length > 0) {
                        metadata.Attributes = node.Attributes;
                    }

                    // Check if metadata needs update
                    let metaNeedsUpdate = true;
                    if (await fs.pathExists(metaPath)) {
                        try {
                            const existingMeta = await fs.readJson(metaPath);
                            if (JSON.stringify(existingMeta) === JSON.stringify(metadata)) {
                                metaNeedsUpdate = false;
                            }
                        } catch (err) {
                            // If read fails, we'll write anyway
                        }
                    }

                    if (metaNeedsUpdate) {
                        await fs.writeJson(metaPath, metadata, { spaces: 2 });
                    }
                } else {
                    // Remove meta file if it exists but shouldn't
                    if (await fs.pathExists(metaPath)) {
                        await fs.remove(metaPath);
                    }
                }
            } else if (node.Type === "ScriptContainer") {
                // NESTED SCRIPTS: Script with children uses init file convention
                // Create a folder for the script and write init.*.luau inside it
                processedPaths.add(fullPath);
                await fs.ensureDir(fullPath);

                // Write the init file (e.g., init.server.luau, init.client.luau, init.luau)
                const initPath = path.join(fullPath, node.InitFileName);
                const newContent = node.InitSource || "";
                processedPaths.add(initPath);

                // Check if init file exists and content is the same
                let needsUpdate = true;
                if (await fs.pathExists(initPath)) {
                    try {
                        const existingContent = await fs.readFile(initPath, 'utf8');
                        if (existingContent === newContent) {
                            needsUpdate = false;
                            stats.unchanged++;
                        }
                    } catch (err) {
                        // If read fails, we'll write anyway
                    }
                }

                if (needsUpdate) {
                    const existed = await fs.pathExists(initPath);
                    await fs.outputFile(initPath, newContent);
                    if (existed) {
                        stats.updated++;
                    } else {
                        stats.created++;
                    }
                }

                // Handle metadata for the init script
                if (node.InitMetadata) {
                    // Meta file for init goes next to init file, named init.meta.json
                    const initMetaPath = path.join(fullPath, node.InitFileName.replace(/\.luau$/, '.meta.json'));
                    processedPaths.add(initMetaPath);

                    let metaNeedsUpdate = true;
                    if (await fs.pathExists(initMetaPath)) {
                        try {
                            const existingMeta = await fs.readJson(initMetaPath);
                            if (JSON.stringify(existingMeta) === JSON.stringify(node.InitMetadata)) {
                                metaNeedsUpdate = false;
                            }
                        } catch (err) {
                            // If read fails, we'll write anyway
                        }
                    }

                    if (metaNeedsUpdate) {
                        await fs.writeJson(initMetaPath, node.InitMetadata, { spaces: 2 });
                    }
                }

                // Process children
                if (node.Children) {
                    for (const child of node.Children) {
                        await processNode(child, fullPath);
                    }
                }
            } else {
                // Container (Folder, Model, etc.)
                processedPaths.add(fullPath);
                await fs.ensureDir(fullPath);

                if (node.Class !== "Folder") {
                    const classJsonPath = path.join(fullPath, "class.json");
                    processedPaths.add(classJsonPath);

                    const newClassData = { className: node.Class };

                    // Check if class.json needs update
                    let classNeedsUpdate = true;
                    if (await fs.pathExists(classJsonPath)) {
                        try {
                            const existingClass = await fs.readJson(classJsonPath);
                            if (existingClass.className === node.Class) {
                                classNeedsUpdate = false;
                            }
                        } catch (err) {
                            // If read fails, we'll write anyway
                        }
                    }

                    if (classNeedsUpdate) {
                        await fs.writeJson(classJsonPath, newClassData);
                    }
                }

                if (node.Children) {
                    for (const child of node.Children) {
                        await processNode(child, fullPath);
                    }
                }
            }
        }

        // Roots contain top-level services
        for (const service of Roots) {
            await processNode(service, projectPath);
        }

        // ORPHAN CLEANUP: In full sync mode, remove files/folders that no longer exist in game
        if (isFullSync && projectExists) {
            await cleanupOrphans(projectPath, processedPaths, stats);
        }

        const deleteCount = payload.Deletes ? payload.Deletes.length : 0;
        console.log(`Sync complete for ${ProjectName} (${PlaceId}): ${stats.created} created, ${stats.updated} updated, ${stats.unchanged} unchanged, ${stats.deleted + deleteCount} deleted`);
    } finally {
        // CRITICAL FIX: Always clear flags even on error
        isSyncing = false;
        syncingPlaceIds.delete(placeIdStr);
        // Clear any changes that may have been queued during sync
        changesMap[placeIdStr] = [];
    }
}

// Recursively clean up files/folders that are no longer in the game
async function cleanupOrphans(dirPath, processedPaths, stats) {
    try {
        const entries = await fs.readdir(dirPath, { withFileTypes: true });

        for (const entry of entries) {
            const entryPath = path.join(dirPath, entry.name);

            if (entry.isDirectory()) {
                // Recurse into subdirectories
                await cleanupOrphans(entryPath, processedPaths, stats);

                // Check if directory is now empty (or only contains orphans we're about to delete)
                const remaining = await fs.readdir(entryPath);
                if (remaining.length === 0) {
                    // Only remove if this directory wasn't processed (orphaned)
                    if (!processedPaths.has(entryPath)) {
                        await fs.remove(entryPath);
                        stats.deleted++;
                    }
                }
            } else {
                // Check if this file was processed
                if (!processedPaths.has(entryPath)) {
                    // Orphaned file - remove it
                    await fs.remove(entryPath);
                    stats.deleted++;
                }
            }
        }
    } catch (err) {
        console.error(`Error during orphan cleanup in ${dirPath}:`, err);
    }
}

module.exports = {
    startWatcher,
    closeWatcher, // LOW FIX #9: Export for graceful shutdown
    getChanges,
    initialSync
};
