const fs = require('node:fs');
const imageSize = require('image-size-upstream');

const detect = imageSize.imageSize || imageSize.default || imageSize;

// Metro 0.83 calls the legacy image-size API with a file path. Keep that
// interface while delegating parsing to the patched upstream release.
function imageSizeCompat(input) {
  return detect(typeof input === 'string' ? fs.readFileSync(input) : input);
}

module.exports = imageSizeCompat;
module.exports.default = imageSizeCompat;
