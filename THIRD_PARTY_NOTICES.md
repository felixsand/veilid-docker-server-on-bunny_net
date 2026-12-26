# Third-party notices

This repository's original files are offered under the MIT License. The image
also contains third-party software; those components retain their own licenses.

- Veilid Server 0.6.0: distributed as an upstream Debian package. The Veilid
  source project identifies itself as MPL-2.0. The installed package's
  copyright and license metadata is retained under `/usr/share/doc` when
  available. Source: https://gitlab.com/veilid/veilid
- Debian Bookworm, Certbot, OpenSSL, socat, gettext, Python, and their runtime
  dependencies retain their respective Debian/upstream licenses. Debian
  package copyright notices are installed under `/usr/share/doc`.
- The Veilid package SHA-256 pin in the Dockerfile was copied from the supplied
  predecessor project. It has not been independently checked against a
  separately authenticated upstream checksum/signature in this build. Verify
  it before publishing a production image.
- The Debian base is pinned to an amd64 image digest. Update it deliberately
  and rebuild/test when applying base-image security updates.

This notice is informational and is not legal advice. Review the upstream
package metadata and applicable distribution obligations before release.
