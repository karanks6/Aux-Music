// Run against a locally started Aux backend.
const assert = require('node:assert/strict');

async function run() {
  const port = process.env.PORT || 3000;
  const response = await fetch(`http://127.0.0.1:${port}/search/podcasts?q=science&limit=5`);
  assert.equal(response.status, 200);
  const { results } = await response.json();
  assert.ok(results.length > 0 && results.length <= 5);
  for (const episode of results) {
    assert.equal(episode.kind, 'podcast-episode');
    assert.equal(episode.episodeContentType, 'audio');
    assert.ok(episode.episodeUrl);
  }
  console.log('Verified', results.length, 'podcast episodes');
}

run().catch(error => { console.error(error); process.exitCode = 1; });
