"""Qdrant index derived from the embeddings stored in MySQL."""
from functools import lru_cache

import httpx

from .config import settings
from .db import engine

DIMENSIONS = 512


class SearchVectorIndex:
    def __init__(self, client, collection):
        self.client = client
        self.path = f"/collections/{collection}"

    def request(self, method, path="", **kwargs):
        response = self.client.request(method, self.path + path, **kwargs)
        response.raise_for_status()
        return response.json()["result"]

    def ensure_collection(self):
        response = self.client.get(self.path)
        if response.status_code != 404:
            response.raise_for_status()
            return
        self.request("PUT", json={
            "vectors": {"size": DIMENSIONS, "distance": "Cosine",
                        "multivector_config": {"comparator": "max_sim"}},
            "hnsw_config": {"m": 0},
        })

    def revisions(self):
        revisions = {}
        offset = None
        while True:
            result = self.request("POST", "/points/scroll", json={
                "limit": 512, "offset": offset, "with_payload": ["revision"], "with_vector": False,
            })
            revisions.update({point["id"]: point["payload"]["revision"] for point in result["points"]})
            offset = result["next_page_offset"]
            if offset is None:
                return revisions

    def upsert(self, points):
        self.request("PUT", "/points", params={"wait": "true"}, json={"points": points})

    def delete(self, ids):
        self.request("POST", "/points/delete", params={"wait": "true"}, json={"points": ids})

    def search(self, vector, ids, min_score):
        result = self.request("POST", "/points/query", json={
            "query": [vector], "filter": {"must": [{"has_id": ids}]},
            "params": {"exact": True}, "score_threshold": min_score, "limit": len(ids),
            "with_payload": False, "with_vector": False,
        })
        points = sorted(result["points"], key=lambda point: (-point["score"], -point["id"]))
        return [(point["id"], point["score"]) for point in points]


@lru_cache(maxsize=2)
def vector_client(url):
    return httpx.Client(base_url=url, timeout=httpx.Timeout(10, connect=2), trust_env=False)


def search_vector_index():
    return SearchVectorIndex(vector_client(settings().ai_search_vector_url), f"{engine.url.database}_media_v1")
