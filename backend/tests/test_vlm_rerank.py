import json
import os
import unittest
from unittest.mock import patch

from PIL import Image

from app.services import vlm_rerank as v


def _fetch(_url):
    return Image.new("RGB", (20, 20), "white")


def _answer(order_of_ids, ids):
    """A model that returns `order_of_ids` best first, using the shown codes."""
    def post(payload):
        texts = [c["text"] for c in payload["messages"][0]["content"] if c["type"] == "text"]
        codes = [t.split()[1].rstrip(":") for t in texts if t.startswith("Product ")]
        # codes are shown in shuffled order; map by position through the seed
        coded = v.shuffled_codes(ids, __import__("hashlib").sha1("|".join(ids).encode()).hexdigest())
        code_of = {item: code for code, item in coded}
        assert codes == [code for code, _ in coded]
        return {"choices": [{"message": {"content": json.dumps({"ranking": [code_of[i] for i in order_of_ids]})}}]}
    return post


class RerankIds(unittest.TestCase):
    ids = ["a", "b", "c", "d"]
    urls = {i: f"http://x/{i}.jpg" for i in ids}
    query = Image.new("RGBA", (30, 30), (0, 0, 0, 0))

    def test_reorders_by_the_models_answer(self):
        out = v.rerank_ids(self.query, self.ids, self.urls, post=_answer(["c", "a", "d", "b"], self.ids), fetch=_fetch)
        self.assertEqual(out, ["c", "a", "d", "b"])

    def test_ids_the_model_left_out_follow_in_search_order(self):
        out = v.rerank_ids(self.query, self.ids, self.urls, post=_answer(["d"], self.ids), fetch=_fetch)
        self.assertEqual(out, ["d", "a", "b", "c"])

    def test_failed_call_keeps_search_order(self):
        def boom(_):
            raise RuntimeError("down")
        self.assertEqual(v.rerank_ids(self.query, self.ids, self.urls, post=boom, fetch=_fetch), self.ids)

    def test_garbage_answer_keeps_search_order(self):
        post = lambda _: {"choices": [{"message": {"content": "not json"}}]}
        self.assertEqual(v.rerank_ids(self.query, self.ids, self.urls, post=post, fetch=_fetch), self.ids)

    def test_candidate_without_picture_is_not_shown_and_stays_behind(self):
        fetch = lambda url: None if url.endswith("a.jpg") else _fetch(url)
        shown = ["b", "c", "d"]
        out = v.rerank_ids(self.query, self.ids, self.urls, post=_answer(["d", "c", "b"], shown), fetch=fetch)
        self.assertEqual(out, ["d", "c", "b", "a"])

    def test_fewer_than_two_pictures_makes_no_call(self):
        def never(_):
            raise AssertionError("should not be called")
        fetch = lambda url: _fetch(url) if url.endswith("b.jpg") else None
        self.assertEqual(v.rerank_ids(self.query, self.ids, self.urls, post=never, fetch=fetch), self.ids)


class Enabled(unittest.TestCase):
    def test_off_unless_switched_on(self):
        with patch.dict(os.environ, {"OPENROUTER_API_KEY": "k"}):
            os.environ.pop("VLM_RERANK", None)
            self.assertFalse(v.enabled())

    def test_needs_a_key_and_can_be_switched_off(self):
        with patch.dict(os.environ, {"OPENROUTER_API_KEY": "", "VLM_RERANK": "on"}):
            self.assertFalse(v.enabled())
        with patch.dict(os.environ, {"OPENROUTER_API_KEY": "k", "VLM_RERANK": "on"}):
            self.assertTrue(v.enabled())
        with patch.dict(os.environ, {"OPENROUTER_API_KEY": "k", "VLM_RERANK": "off"}):
            self.assertFalse(v.enabled())

    def test_default_model_is_haiku(self):
        self.assertEqual(v.DEFAULT_MODEL, "anthropic/claude-haiku-5.5")


if __name__ == "__main__":
    unittest.main()
