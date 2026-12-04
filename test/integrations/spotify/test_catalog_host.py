"""Run with python3 -B test/integrations/spotify/test_catalog_host.py."""
import base64
import hashlib
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

helper = Path(__file__).resolve().parents[3] / "tool/audio/spotify/spotify-catalog"
spec = spec_from_loader("spotify_catalog", SourceFileLoader("spotify_catalog", str(helper)))
host = module_from_spec(spec)
spec.loader.exec_module(host)


def token(access="access", refresh="refresh"):
    result = {"token_type": "Bearer", "access_token": access, "expires_in": 3600}
    if refresh:
        result["refresh_token"] = refresh
    return result


def item(kind, name):
    return {"type": kind, "uri": f"spotify:{kind}:" + "A" * 22, "name": name,
            "artists": [{"name": "Artist"}], "owner": {"display_name": "Listener"}}


class CatalogTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.fetch = Mock()
        self.catalog = host.Catalog(self.directory, self.fetch)
        self.client = "01ab" * 8

    def sign_in(self):
        (self.directory / "client-id").write_text(self.client)
        self.fetch.return_value = token()
        self.catalog.store_tokens({}, self.client)
        self.fetch.reset_mock()

    def test_album_and_playlist_cover_selection_and_private_cache(self):
        def url(char):
            return "https://i.scdn.co/image/" + char * 40
        images = [{"width": w, "url": url(c)} for w, c in [(640, "a"), (64, "b"), (300, "c")]]
        for kind in ("track", "album", "playlist"):
            art = {"album": {"images": images}} if kind == "track" else {"images": images}
            self.assertEqual(host.compact_item({**item(kind, "Title"), **art})["artworkUrl"], url("c"))
        for candidate in ["https://image-cdn-fa.spotifycdn.com/image/" + "a" * 40,
                          "https://image-cdn-ak.spotifycdn.com/image/" + "b" * 40,
                          "https://mosaic.scdn.co/300/" + "c" * 160]:
            self.assertEqual(host.cover_url([{"url": candidate}]), candidate)
        png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8"
                               "/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")
        self.assertEqual(host.image_dimensions(png), (1, 1))
        fetch = Mock(return_value=png)
        cache = host.ArtworkCache(self.directory / "cache", fetch, limit=1)
        self.catalog.artwork = cache
        # The same public cover works before account setup and is downloaded once.
        path = Path(self.catalog.dispatch({"method": "artwork", "url": url("c")})["path"])
        self.assertEqual(path.read_bytes(), png)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(str(path), cache.resolve(url("c")))
        fetch.assert_called_once_with(url("c"))
        self.assertIsNone(cache.resolve("http://127.0.0.1/"))
        self.assertIsNone(cache.resolve("https://i.scdn.co@evil.example/image/" + "a" * 40))
        cache.resolve(url("b"))
        self.assertFalse(path.exists())

    def test_cdn_image_bounds_and_redirect(self):
        url = "https://i.scdn.co/image/" + "a" * 40
        jpeg = bytes.fromhex("ffd8 ffc0 000b 08 012c 0280 01 01 11 00 ffd9")
        with patch.object(host.http.client, "HTTPSConnection") as connection:
            client = connection.return_value
            response = client.getresponse.return_value
            response.status = 302
            self.assertIsNone(host.download_cover(url))
            response.read.assert_not_called()
            response.status = 200
            response.read.return_value = jpeg
            self.assertEqual(host.image_dimensions(jpeg), (640, 300))
            self.assertEqual(host.download_cover(url), jpeg)
            response.read.assert_called_with(host._MAX_ART_BYTES + 1)
            for invalid in [jpeg[:7], jpeg.replace(bytes.fromhex("0280"), bytes.fromhex("1000")),
                            jpeg + b"0" * host._MAX_ART_BYTES]:
                response.read.return_value = invalid
                self.assertIsNone(host.download_cover(url))

    def test_liked_track_status_save_and_remove_use_track_uris(self):
        self.sign_in()
        uri = "spotify:track:" + "B" * 22
        req = {"method": "isTrackSaved", "uri": uri}
        self.fetch.side_effect = [[False], None, [True], None, [False]]
        self.assertEqual(self.catalog.dispatch(req), {"saved": False})
        self.assertEqual(self.catalog.dispatch({**req, "method": "setTrackSaved", "saved": True}), {})
        self.assertEqual(self.catalog.dispatch(req), {"saved": True})
        self.assertEqual(self.catalog.dispatch({**req, "method": "setTrackSaved", "saved": False}), {})
        self.assertEqual(self.catalog.dispatch(req), {"saved": False})
        calls = self.fetch.call_args_list
        self.assertEqual([call.kwargs["method"] for call in calls], ["GET", "PUT", "GET", "DELETE", "GET"])
        for call in calls:
            url = urlsplit(call.args[1])
            self.assertEqual(call.args[0], "api.spotify.com")
            self.assertEqual(url.path, "/v1/me/library/contains" if call.kwargs["method"] == "GET" else "/v1/me/library")
            self.assertEqual(parse_qs(url.query), {"uris": [uri]})
        self.fetch.reset_mock()
        for bad in [None, "spotify:episode:" + "B" * 22, "spotify:track:a", uri + "," + uri]:
            with self.assertRaises(host.CatalogError):
                self.catalog.dispatch({**req, "uri": bad})
        with self.assertRaises(host.CatalogError):
            self.catalog.dispatch({**req, "method": "setTrackSaved", "saved": "false"})
        self.fetch.assert_not_called()

    def test_old_grant_remains_readable_and_cannot_gain_write_access_on_refresh(self):
        self.sign_in()
        session = self.catalog.session()
        session.pop("scope")
        session["expires"] = 0
        self.catalog.token_file.write_text(json.dumps(session))
        uri = "spotify:track:" + "A" * 22
        self.fetch.side_effect = [token("renewed", None), [True]]
        self.assertEqual(self.catalog.dispatch({"method": "isTrackSaved", "uri": uri}), {"saved": True})
        self.assertEqual(self.catalog.session()["scope"], host.READ_SCOPES)
        self.fetch.reset_mock()
        with self.assertRaises(host.AuthorizationRequired):
            self.catalog.dispatch({"method": "setTrackSaved", "uri": uri, "saved": False})
        self.fetch.assert_not_called()
        self.assertEqual(self.catalog.state(), "connected")
        self.catalog.token_file.unlink()
        with self.assertRaises(host.AuthorizationRequired):
            self.catalog.dispatch({"method": "isTrackSaved", "uri": uri})

    def test_library_http_boolean_arrays_and_bodyless_success(self):
        with patch.object(host.http.client, "HTTPSConnection") as conn:
            response = conn.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = b"[false]"
            self.assertEqual(host.request_json("api.spotify.com", "/v1/me/library/contains",
                                               response_type=list), [False])
            for method, status in [("PUT", 200), ("DELETE", 204)]:
                response.status = status
                response.read.return_value = b""
                self.assertIsNone(host.request_json("api.spotify.com", "/v1/me/library", method=method,
                                                     response_type=None))
                self.assertEqual(conn.return_value.request.call_args.args[:3], (method, "/v1/me/library", None))
            response.status = 403
            response.read.return_value = b'{"error":{"message":"Insufficient client scope"}}'
            self.sign_in()
            self.catalog.fetch = host.request_json
            with self.assertRaises(host.AuthorizationRequired):
                self.catalog.dispatch({"method": "setTrackSaved", "uri": "spotify:track:" + "A" * 22, "saved": True})
            response.read.return_value = b'{"error":{"message":"App access denied"}}'
            with self.assertRaisesRegex(host.CatalogError, "allowed in your app dashboard"):
                self.catalog.dispatch({"method": "setTrackSaved", "uri": "spotify:track:" + "A" * 22, "saved": False})

    def test_browser_pkce_state_and_private_session(self):
        self.assertEqual(self.catalog.dispatch({"method": "account"}), {"state": "unconfigured"})
        (self.directory / "client-id").write_text(self.client)
        self.assertEqual(self.catalog.state(), "signedOut")
        with (patch.object(host, "ThreadingHTTPServer"), patch.object(self.catalog, "listen_for_callback"),
              patch.object(host.subprocess, "Popen") as browser):
            browser.return_value.wait.return_value = 0
            self.catalog.authorize()
            auth = urlsplit(browser.call_args.args[0][1])
        fields = parse_qs(auth.query)
        self.assertEqual(auth.hostname, "accounts.spotify.com")
        self.assertEqual(fields["redirect_uri"], [host.REDIRECT])
        self.assertEqual(fields["code_challenge_method"], ["S256"])
        self.assertIn("user-library-modify", fields["scope"][0].split())
        self.assertEqual(self.catalog.state(), "connecting")
        with self.assertRaises(host.CatalogError):
            self.catalog.callback({"state": ["wrong"], "code": ["bad"]})
        self.assertEqual(self.catalog.state(), "connecting")
        self.fetch.return_value = token()
        self.catalog.callback({"state": fields["state"], "code": ["good"]})
        form = self.fetch.call_args.kwargs["form"]
        hashed = hashlib.sha256(form["code_verifier"].encode()).digest()
        self.assertEqual(base64.urlsafe_b64encode(hashed).decode().rstrip("="), fields["code_challenge"][0])
        self.assertEqual(self.catalog.token_file.stat().st_mode & 0o777, 0o600)
        self.assertEqual(form["code"], "good")
        self.assertEqual(self.catalog.state(), "connected")
        self.catalog.dispatch({"method": "signOut"})
        self.assertEqual(self.catalog.state(), "signedOut")
        self.assertFalse(self.catalog.token_file.exists())
        with self.assertRaises(host.CatalogError):
            self.catalog.callback({"state": fields["state"], "code": ["reuse"]})
        self.assertEqual(self.fetch.call_count, 1)

    def test_refresh_after_401_preserves_refresh_token_and_retries_once(self):
        self.sign_in()
        self.fetch.side_effect = [host.SpotifyError(401, None, None),
                                  token("new-access", None), {"display_name": "Listener"}]
        self.assertEqual(self.catalog.dispatch({"method": "profile"}), {"name": "Listener"})
        self.assertEqual(self.fetch.call_args_list[1].kwargs["form"], {
            "client_id": self.client, "grant_type": "refresh_token", "refresh_token": "refresh"})
        self.assertEqual(self.fetch.call_args.kwargs["token"], "new-access")
        self.assertEqual(json.loads(self.catalog.token_file.read_text())["refresh_token"], "refresh")

    def test_revoked_grant_and_rate_limit(self):
        self.sign_in()
        self.fetch.side_effect = host.SpotifyError(429, None, "60")
        for _ in range(2):
            with self.assertRaisesRegex(host.CatalogError, "seconds"):
                self.catalog.dispatch({"method": "playlists"})
        self.assertEqual(self.fetch.call_count, 1)
        self.catalog.retry_at = 0
        self.fetch.side_effect = [host.SpotifyError(401, None, None),
                                  host.SpotifyError(400, "invalid_grant", None)]
        with self.assertRaisesRegex(host.CatalogError, "Sign in"):
            self.catalog.dispatch({"method": "playlists"})
        self.assertEqual(self.catalog.state(), "signedOut")

    def test_library_and_search_filter_unplayable_and_page_by_catalog_offset(self):
        self.sign_in()
        self.fetch.return_value = {"tracks": {"items": [None, item("track", "Track")], "next": "ignored"},
                                   "albums": {"items": [item("album", "Album")]},
                                   "playlists": {"items": [item("playlist", "Playlist")]}}
        results = self.catalog.dispatch({"method": "search", "query": "R&B", "offset": 10})
        self.assertEqual(results["nextOffset"], 20)
        self.assertEqual([it["subtitle"] for it in results["items"]], ["Artist", "Artist", "Listener"])
        self.assertEqual(parse_qs(urlsplit(self.fetch.call_args.args[1]).query),
                         {"q": ["R&B"], "type": ["track,album,playlist"], "limit": ["10"], "offset": ["10"]})
        self.fetch.return_value = {"items": [{"track": item("track", "Saved")}, {"track": None},
                                             {"track": {**item("track", "Unavailable"), "is_playable": False}}]}
        result = self.catalog.dispatch({"method": "savedTracks"})
        self.assertIsNone(result["nextOffset"])
        self.assertEqual([it["title"] for it in result["items"]], ["Saved"])
        self.assertTrue(self.fetch.call_args.args[1].startswith("/v1/me/tracks?"))
        self.fetch.return_value = {"items": [item("playlist", "My list")]}
        self.assertEqual(self.catalog.dispatch({"method": "playlists"})["items"][0]["title"], "My list")
        self.assertTrue(self.fetch.call_args.args[1].startswith("/v1/me/playlists?"))


if __name__ == "__main__":
    unittest.main()
