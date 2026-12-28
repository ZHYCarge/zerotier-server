const http = require('http');
const fs = require('fs');
const path = require('path');
const downloadTokens = require('./download_tokens');

const directory = '/app/dist';
const port = Number(process.env.FILE_SERVER_PORT || 3000);

// The old shared key is no longer accepted. Remove it after an upgrade.
const legacyKey = '/app/config/file_server.key';
if (fs.existsSync(legacyKey)) fs.unlinkSync(legacyKey);

const server = http.createServer((request, response) => {
  response.setHeader('Cache-Control', 'no-store');
  response.setHeader('X-Content-Type-Options', 'nosniff');
  let isAuthorized;
  try {
    isAuthorized = downloadTokens.authorized(request.headers.authorization);
  } catch (error) {
    console.error('Download token database error:', error.message);
    response.writeHead(503);
    response.end('Token database unavailable');
    return;
  }
  if (!isAuthorized) {
    response.writeHead(401, { 'WWW-Authenticate': 'Bearer' });
    response.end('Unauthorized');
    return;
  }
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    response.writeHead(405, { Allow: 'GET, HEAD' });
    response.end();
    return;
  }

  let name;
  try {
    name = new URL(request.url, 'http://localhost').pathname.slice(1);
  } catch (_) {
    response.writeHead(400);
    response.end();
    return;
  }
  if (name !== 'planet' && !/^[0-9a-f]+\.moon$/i.test(name)) {
    response.writeHead(404);
    response.end();
    return;
  }

  const target = path.join(directory, name);
  fs.realpath(directory, (directoryError, realDirectory) => {
    if (directoryError) {
      response.writeHead(500);
      response.end();
      return;
    }
    fs.realpath(target, (fileError, realFile) => {
      if (fileError || path.dirname(realFile) !== realDirectory) {
        response.writeHead(404);
        response.end();
        return;
      }
      fs.stat(realFile, (statError, stats) => {
        if (statError || !stats.isFile()) {
          response.writeHead(404);
          response.end();
          return;
        }
        response.writeHead(200, {
          'Content-Type': 'application/octet-stream',
          'Content-Length': stats.size,
          'Content-Disposition': `attachment; filename="${name}"`,
        });
        if (request.method === 'HEAD') {
          response.end();
          return;
        }
        const stream = fs.createReadStream(realFile);
        stream.on('error', () => response.destroy());
        stream.pipe(response);
      });
    });
  });
});

server.listen(port, '0.0.0.0', () => {
  console.log(`File server listening on port ${port}`);
});
