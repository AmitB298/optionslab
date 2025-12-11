"use strict";
/**
 * db-worker.ts — duckdb version
 * Uses a file-backed DuckDB database at data/trading.duckdb
 * NOTE: duckdb Node API uses callbacks/promises; this is a minimal example.
 */
const path = require("path");
const duckdb = require("duckdb");
// ensure the data directory exists
const fs = require("fs");
const dataDir = path.join(__dirname, "..", "..", "data");
if (!fs.existsSync(dataDir))
    fs.mkdirSync(dataDir, { recursive: true });
const dbPath = path.join(dataDir, "trading.duckdb");
const db = new duckdb.Database(dbPath);
// Run schema creation
db.run(`
CREATE TABLE IF NOT EXISTS ticks (
  id BIGINT PRIMARY KEY,
  symbol VARCHAR,
  price DOUBLE,
  size INTEGER,
  ts BIGINT
);
`, (err) => {
    if (err)
        console.error("duckdb schema error:", err);
    else
        console.log("duckdb schema ready:", dbPath);
});
// Simple insert helper (example)
function insertTick(tick) {
    // Use a prepared statement or parameterized run in real code
    db.run("INSERT INTO ticks (id, symbol, price, size, ts) VALUES (?, ?, ?, ?, ?)", [tick.id || Date.now(), tick.symbol, tick.price, tick.size, tick.ts], (err) => {
        if (err)
            console.error("insert error:", err);
    });
}
module.exports = { insertTick, db };
