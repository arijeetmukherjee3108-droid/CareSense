import logging
import math
import os
import re
from collections import Counter
from dataclasses import dataclass
from typing import List, Optional

import numpy as np
import requests

logger = logging.getLogger("caresense.rag")

DEFAULT_KB_DIR = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "kb",
)

_EMBEDDING_URL = (
    "https://generativelanguage.googleapis.com/v1beta/models/"
    "gemini-embedding-2:embedContent"
)

_STOPWORDS = {
    "a", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does",
    "for", "from", "how", "i", "in", "is", "it", "me", "my", "of", "on",
    "or", "please", "should", "tell", "that", "the", "this", "to", "what",
    "when", "where", "which", "who", "with", "would", "you", "your",
}

_TOKEN_PATTERN = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")

_RED_FLAG_PATTERNS = [
    re.compile(r"\b(can'?t|cannot|trouble|difficulty|hard to|struggling to)\s+(breathe|breathing)\b", re.IGNORECASE),
    re.compile(r"\bshortness of breath\b", re.IGNORECASE),
    re.compile(r"\b(wheezing|throat\s+(?:is\s+)?closing)\b", re.IGNORECASE),
    re.compile(r"\b(face|facial|lips?|tongue|throat)\s+(?:is\s+|are\s+)?(swelling|swollen|swells)\b", re.IGNORECASE),
    re.compile(r"\b(swelling|swollen)\s+(?:of|in|on)\s+(?:my\s+)?(face|lips?|tongue|throat)\b", re.IGNORECASE),
    re.compile(r"\b(severe\s+allergic\s+reaction|anaphylaxis|anaphylactic)\b", re.IGNORECASE),
    re.compile(r"\b(overdose|overdosed|took\s+too\s+many|too\s+much\s+medicine)\b", re.IGNORECASE),
    re.compile(r"\b(uncontrolled|heavy|won'?t\s+stop|non[\s-]?stop|rapidly)\s+(bleeding|bleeds?)\b", re.IGNORECASE),
    re.compile(r"\bbleeding\s+(?:won'?t|will\s+not|doesn'?t)\s+stop\b", re.IGNORECASE),
    re.compile(r"\bulcerat(ing|ed|ion)\b", re.IGNORECASE),
    re.compile(r"\bchest\s+pain\b", re.IGNORECASE),
    re.compile(r"\b(loss of consciousness|passed out|unconscious|seizure|seizures)\b", re.IGNORECASE),
]


@dataclass
class KBChunk:
    title: str
    category: str
    source_file: str
    content: str

    def to_source_dict(self) -> dict:
        return {
            "title": self.title,
            "category": self.category,
            "source_file": self.source_file,
        }


def detect_red_flags(message: str) -> bool:
    """Return True if the user message mentions urgent dermatological or medication red flags."""
    if not message or not message.strip():
        return False
    return any(pattern.search(message) for pattern in _RED_FLAG_PATTERNS)


def _tokenize(text: str) -> List[str]:
    if not text:
        return []
    tokens = _TOKEN_PATTERN.findall(text.lower())
    return [t for t in tokens if t not in _STOPWORDS and len(t) > 1 or "-" in t]


def _parse_frontmatter_and_body(raw_text: str, default_category: str):
    """Extract optional YAML frontmatter category and return (category, body)."""
    category = default_category
    body = raw_text

    if raw_text.startswith("---"):
        parts = raw_text.split("---", 2)
        if len(parts) == 3:
            frontmatter, body = parts[1], parts[2]
            cat_match = re.search(r"^\s*category\s*:\s*([A-Za-z0-9_\-]+)\s*$", frontmatter, re.MULTILINE)
            if cat_match:
                category = cat_match.group(1).strip().lower()

    return category, body


def _load_markdown_chunks(kb_dir: str) -> List[KBChunk]:
    """Dynamically load all *.md files from kb_dir and split on '## ' headings."""
    chunks: List[KBChunk] = []
    if not os.path.isdir(kb_dir):
        logger.warning("Knowledge base directory not found: %s", kb_dir)
        return chunks

    for filename in sorted(os.listdir(kb_dir)):
        if not filename.lower().endswith(".md"):
            continue
        filepath = os.path.join(kb_dir, filename)
        if not os.path.isfile(filepath):
            continue

        with open(filepath, "r", encoding="utf-8") as f:
            raw_text = f.read()

        default_category = os.path.splitext(filename)[0].lower()
        category, body = _parse_frontmatter_and_body(raw_text, default_category)

        # Split strictly on level-2 markdown headings ('## ').
        sections = re.split(r"(?m)^##\s+", body)
        for section in sections[1:]:
            lines = section.splitlines()
            if not lines:
                continue
            title = lines[0].strip()
            content = "\n".join(lines[1:]).strip()
            if not title or not content:
                continue
            chunks.append(
                KBChunk(
                    title=title,
                    category=category,
                    source_file=filename,
                    content=content,
                )
            )

    return chunks


def _cosine_similarity(a: np.ndarray, b: np.ndarray) -> float:
    norm_a = float(np.linalg.norm(a))
    norm_b = float(np.linalg.norm(b))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return float(np.dot(a, b) / (norm_a * norm_b))


class KnowledgeBaseRAG:
    """Dynamic Markdown KB loader with Gemini embeddings and TF-IDF lexical fallback."""

    def __init__(self, kb_dir: str = DEFAULT_KB_DIR):
        self.kb_dir = kb_dir
        self.chunks: List[KBChunk] = []
        self.embeddings: Optional[np.ndarray] = None
        self._doc_term_freqs: List[Counter] = []
        self._title_tokens: List[set] = []
        self._idf: dict = {}

    def load(self, api_key: str = "", compute_embeddings: bool = True) -> int:
        self.chunks = _load_markdown_chunks(self.kb_dir)
        self._build_lexical_index()
        self.embeddings = None

        if compute_embeddings and api_key and self.chunks:
            self._build_embeddings(api_key)

        logger.info(
            "Loaded %d KB chunks from %s (embeddings=%s).",
            len(self.chunks),
            self.kb_dir,
            self.embeddings is not None,
        )
        return len(self.chunks)

    def _build_lexical_index(self) -> None:
        self._doc_term_freqs = []
        self._title_tokens = []
        df: Counter = Counter()

        for chunk in self.chunks:
            t_tokens = _tokenize(chunk.title)
            c_tokens = _tokenize(chunk.content)
            all_tokens = t_tokens + c_tokens
            tf = Counter(all_tokens)
            self._doc_term_freqs.append(tf)
            self._title_tokens.append(set(t_tokens))
            for term in tf.keys():
                df[term] += 1

        n_docs = max(len(self.chunks), 1)
        self._idf = {
            term: math.log((n_docs + 1.0) / (freq + 1.0)) + 1.0
            for term, freq in df.items()
        }

    def _embed_text(self, text: str, api_key: str) -> Optional[np.ndarray]:
        try:
            resp = requests.post(
                f"{_EMBEDDING_URL}?key={api_key}",
                json={
                    "model": "models/gemini-embedding-2",
                    "content": {"parts": [{"text": text}]},
                },
                timeout=15,
            )
            if resp.status_code != 200:
                logger.warning("Embedding API returned HTTP %d.", resp.status_code)
                return None
            data = resp.json()
            values = data.get("embedding", {}).get("values")
            if isinstance(values, list) and len(values) > 0:
                return np.array(values, dtype=np.float32)
            return None
        except Exception as exc:
            logger.warning("Embedding request failed: %s", exc)
            return None

    def _build_embeddings(self, api_key: str) -> None:
        emb_list: List[np.ndarray] = []
        for chunk in self.chunks:
            combined = f"{chunk.title}\n{chunk.content}"
            vec = self._embed_text(combined, api_key)
            if vec is None:
                logger.warning(
                    "Falling back to lexical TF-IDF retrieval because embedding failed for chunk '%s'.",
                    chunk.title,
                )
                self.embeddings = None
                return
            emb_list.append(vec)

        if emb_list:
            self.embeddings = np.vstack(emb_list)

    def _lexical_scores(self, query: str, candidate_indices: List[int]) -> List[tuple]:
        q_tokens = _tokenize(query)
        if not q_tokens:
            return [(idx, 0.0) for idx in candidate_indices]

        q_counts = Counter(q_tokens)
        scored: List[tuple] = []
        for idx in candidate_indices:
            tf = self._doc_term_freqs[idx]
            title_set = self._title_tokens[idx]
            score = 0.0
            for term, q_freq in q_counts.items():
                doc_freq = tf.get(term, 0)
                if doc_freq > 0:
                    idf = self._idf.get(term, 1.0)
                    term_score = (1.0 + math.log(doc_freq)) * idf * q_freq
                    if term in title_set:
                        term_score *= 2.0
                    score += term_score
            scored.append((idx, score))
        return scored

    def retrieve(
        self,
        query: str,
        top_k: int = 3,
        category: Optional[str] = None,
        api_key: str = "",
    ) -> List[KBChunk]:
        if not self.chunks or top_k <= 0:
            return []

        norm_category = category.strip().lower() if category else "all"
        if norm_category in ("", "all"):
            candidate_indices = list(range(len(self.chunks)))
        else:
            candidate_indices = [
                i for i, chunk in enumerate(self.chunks)
                if chunk.category == norm_category
            ]
            if not candidate_indices:
                return []

        scored: List[tuple] = []
        if self.embeddings is not None and api_key:
            q_vec = self._embed_text(query, api_key)
            if q_vec is not None:
                scored = [
                    (idx, _cosine_similarity(q_vec, self.embeddings[idx]))
                    for idx in candidate_indices
                ]

        if not scored:
            scored = self._lexical_scores(query, candidate_indices)

        scored.sort(key=lambda item: item[1], reverse=True)

        # Prefer strictly positive lexical matches when using lexical scoring.
        positive = [item for item in scored if item[1] > 0.0]
        selected = positive[:top_k] if positive else []
        return [self.chunks[idx] for idx, _ in selected]


rag_engine = KnowledgeBaseRAG()
