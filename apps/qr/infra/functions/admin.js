// qr.mattagreen.com/admin and /admin/* (admin app in S3), viewer request. The CloudFront
// behaviors match exactly those two patterns, so /admin-event etc. never reach this function
// (and slugs starting with 'admin' are reserved anyway).
// The admin app is a single-page app: /admin and /admin/<route> (no file extension) get
// /admin/index.html. Real files (/admin/assets/x.js, /admin/config.json) pass through.
// Done here instead of distribution-wide custom error responses, which would turn real errors on
// the short links and the API into 200s.
function handler(event) {
  var request = event.request;
  var uri = request.uri;
  if (uri === '/admin' || uri === '/admin/') {
    request.uri = '/admin/index.html';
    return request;
  }
  var last = uri.substring(uri.lastIndexOf('/') + 1);
  if (last.indexOf('.') === -1) {
    request.uri = '/admin/index.html';
  }
  return request;
}
