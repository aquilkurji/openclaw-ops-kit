#!/usr/bin/env python3
"""
Capability Radar v0.1
Automatically discovers new tools, libraries, APIs, models, and skills relevant to our projects.
Scans: GitHub, HuggingFace, ClawHub, Hacker News
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path
from typing import Dict, List, Tuple, Optional, Any
from urllib.error import URLError, HTTPError

# ============================================================================
# CONFIGURATION
# ============================================================================

KEYWORDS = {
    # Core project keywords (weight 3)
    "polymarket": 3, "copy trading": 3, "gann": 3, "mimik": 3,
    "openclaw": 3, "clawd": 3,
    
    # High relevance (weight 2)
    "mcp": 2, "claude": 2, "agent": 2, "autonomous": 2,
    "trading bot": 2, "crypto": 2, "defi": 2,
    "security": 2, "sentinel": 2, "macos": 2,
    
    # Medium relevance (weight 1)
    "llm": 1, "cli": 1, "automation": 1, "python": 1,
    "rust": 1, "typescript": 1, "api": 1, "webhook": 1,
    "discord bot": 1, "telegram bot": 1, "whisper": 1,
    "text-to-speech": 1, "embedding": 1, "rag": 1,
}

PREFERRED_LANGUAGES = {"Python", "Rust", "TypeScript", "Go", "Swift"}

HF_PIPELINE_TAGS = {
    "text-generation", "text-to-image", "automatic-speech-recognition",
    "feature-extraction", "text-classification"
}

GITHUB_QUERIES = [
    ("ai agent", 50),
    ("mcp server", 20),
    ("claude code", 20),
    ("polymarket", 10),
    ("trading bot", 30),
    ("macos automation", 20),
    ("openclaw OR clawd", 0),
]

RADAR_DIR = Path.home() / ".openclaw" / "radar"
SEEN_FILE = RADAR_DIR / "seen.json"

# ============================================================================
# UTILITIES
# ============================================================================

def log_verbose(msg: str, verbose: bool):
    """Print to stderr if verbose mode enabled."""
    if verbose:
        print(f"[RADAR] {msg}", file=sys.stderr)

def fetch_json(url: str, headers: Optional[Dict[str, str]] = None) -> Optional[Dict]:
    """Fetch JSON from URL with error handling."""
    try:
        req = urllib.request.Request(url, headers=headers or {})
        with urllib.request.urlopen(req, timeout=10) as response:
            return json.loads(response.read().decode('utf-8'))
    except (URLError, HTTPError, json.JSONDecodeError) as e:
        return None

def calculate_score(item: Dict[str, Any], source: str) -> Tuple[int, List[str]]:
    """
    Calculate relevance score (0-100) for an item.
    Returns: (score, matched_keywords)
    """
    score = 0
    matched = []
    
    # Build searchable text based on source
    if source == "github":
        text = f"{item.get('full_name', '')} {item.get('description', '')} {' '.join(item.get('topics', []))}".lower()
    elif source == "hf":
        text = f"{item.get('modelId', '')} {item.get('pipeline_tag', '')}".lower()
    elif source == "clawhub":
        text = f"{item.get('slug', '')} {item.get('name', '')} {item.get('summary', '')}".lower()
    elif source == "hn":
        text = f"{item.get('title', '')}".lower()
    else:
        text = ""
    
    # Keyword matching
    for keyword, weight in KEYWORDS.items():
        if keyword.lower() in text:
            score += weight * 10
            matched.append(keyword)
    
    # GitHub-specific bonuses
    if source == "github":
        stars = item.get('stargazers_count', 0)
        if stars > 1000:
            score += 10
        elif stars > 100:
            score += 5
        
        language = item.get('language', '')
        if language in PREFERRED_LANGUAGES:
            score += 5
    
    # HuggingFace-specific bonuses
    if source == "hf":
        downloads = item.get('downloads', 0)
        if downloads > 10000:
            score += 10
    
    return min(score, 100), matched

def load_seen() -> Dict[str, Dict[str, str]]:
    """Load seen items from state file."""
    if not SEEN_FILE.exists():
        return {"github": {}, "hf": {}, "clawhub": {}, "hn": {}}
    
    try:
        with open(SEEN_FILE, 'r') as f:
            return json.load(f)
    except (json.JSONDecodeError, IOError):
        return {"github": {}, "hf": {}, "clawhub": {}, "hn": {}}

def save_seen(seen: Dict[str, Dict[str, str]]):
    """Save seen items to state file."""
    RADAR_DIR.mkdir(parents=True, exist_ok=True)
    with open(SEEN_FILE, 'w') as f:
        json.dump(seen, f, indent=2)

def prune_seen(seen: Dict[str, Dict[str, str]]) -> Dict[str, Dict[str, str]]:
    """Remove entries older than 30 days."""
    cutoff = (datetime.now() - timedelta(days=30)).strftime("%Y-%m-%d")
    
    for source in seen:
        seen[source] = {
            key: date for key, date in seen[source].items()
            if date >= cutoff
        }
    
    return seen

# ============================================================================
# DATA SOURCE FETCHERS
# ============================================================================

def fetch_github(days: int, verbose: bool) -> List[Dict[str, Any]]:
    """Fetch trending GitHub repositories."""
    log_verbose(f"Fetching GitHub repos (last {days} days)...", verbose)
    
    results = []
    cutoff_date = (datetime.now() - timedelta(days=days)).strftime("%Y-%m-%d")
    
    for query, min_stars in GITHUB_QUERIES:
        search_query = f"{query} stars:>{min_stars} pushed:>{cutoff_date}"
        url = f"https://api.github.com/search/repositories?q={urllib.parse.quote(search_query)}&sort=stars&order=desc&per_page=10"
        
        log_verbose(f"  Query: {query} (min stars: {min_stars})", verbose)
        
        data = fetch_json(url, {"Accept": "application/vnd.github.v3+json"})
        
        if data and 'items' in data:
            for repo in data['items']:
                results.append({
                    'full_name': repo['full_name'],
                    'description': repo.get('description', ''),
                    'stargazers_count': repo['stargazers_count'],
                    'language': repo.get('language'),
                    'topics': repo.get('topics', []),
                    'created_at': repo['created_at'],
                    'pushed_at': repo['pushed_at'],
                    'html_url': repo['html_url'],
                })
            log_verbose(f"    Found {len(data['items'])} repos", verbose)
        else:
            log_verbose(f"    Failed to fetch", verbose)
        
        # Rate limiting: 6 seconds between requests
        time.sleep(6)
    
    # Deduplicate repos appearing in multiple queries
    seen_repos = {}
    for repo in results:
        key = repo['full_name']
        if key not in seen_repos or repo['stargazers_count'] > seen_repos[key]['stargazers_count']:
            seen_repos[key] = repo
    
    deduped = list(seen_repos.values())
    log_verbose(f"GitHub: {len(results)} total fetched, {len(deduped)} unique repos", verbose)
    return deduped

def fetch_huggingface(verbose: bool) -> List[Dict[str, Any]]:
    """Fetch trending HuggingFace models."""
    log_verbose("Fetching HuggingFace models...", verbose)
    
    url = "https://huggingface.co/api/models?sort=lastModified&direction=-1&limit=50"
    data = fetch_json(url)
    
    if not data:
        log_verbose("  Failed to fetch HF models", verbose)
        return []
    
    results = []
    for model in data:
        pipeline_tag = model.get('pipeline_tag')
        downloads = model.get('downloads', 0)
        likes = model.get('likes', 0)
        
        # Filter by pipeline tags and popularity
        if pipeline_tag in HF_PIPELINE_TAGS and (downloads > 100 or likes > 10):
            results.append({
                'modelId': model['modelId'],
                'pipeline_tag': pipeline_tag,
                'lastModified': model.get('lastModified'),
                'downloads': downloads,
                'likes': likes,
            })
    
    log_verbose(f"HuggingFace: {len(results)} relevant models", verbose)
    return results

def fetch_clawhub(verbose: bool) -> List[Dict[str, Any]]:
    """Fetch ClawHub skills."""
    log_verbose("Fetching ClawHub skills...", verbose)
    
    try:
        result = subprocess.run(
            ['clawhub', 'explore', '--limit', '20', '--no-input'],
            capture_output=True,
            text=True,
            timeout=30
        )
        
        if result.returncode != 0:
            log_verbose("  clawhub command failed", verbose)
            return []
        
        # Parse output (assuming JSON lines or structured output)
        # This is a simplified parser - adjust based on actual clawhub output
        results = []
        for line in result.stdout.strip().split('\n'):
            if not line.strip():
                continue
            # Try to parse as JSON first
            try:
                skill = json.loads(line)
                results.append({
                    'slug': skill.get('slug', ''),
                    'name': skill.get('name', ''),
                    'summary': skill.get('summary', ''),
                })
            except json.JSONDecodeError:
                # If not JSON, try to parse text output
                # Format might be: "slug-name - Summary text"
                if ' - ' in line:
                    parts = line.split(' - ', 1)
                    results.append({
                        'slug': parts[0].strip(),
                        'name': parts[0].strip(),
                        'summary': parts[1].strip() if len(parts) > 1 else '',
                    })
        
        log_verbose(f"ClawHub: {len(results)} skills", verbose)
        return results
        
    except (subprocess.TimeoutExpired, FileNotFoundError):
        log_verbose("  clawhub not available", verbose)
        return []

def fetch_hackernews(verbose: bool) -> List[Dict[str, Any]]:
    """Fetch top Hacker News stories."""
    log_verbose("Fetching Hacker News stories...", verbose)
    
    # Get top story IDs
    top_ids_url = "https://hacker-news.firebaseio.com/v0/topstories.json"
    top_ids = fetch_json(top_ids_url)
    
    if not top_ids:
        log_verbose("  Failed to fetch HN top stories", verbose)
        return []
    
    results = []
    for story_id in top_ids[:30]:  # Fetch top 30
        story_url = f"https://hacker-news.firebaseio.com/v0/item/{story_id}.json"
        story = fetch_json(story_url)
        
        if story and story.get('score', 0) > 50:
            # Check if title matches any keywords
            title = story.get('title', '').lower()
            if any(keyword.lower() in title for keyword in KEYWORDS.keys()):
                results.append({
                    'id': story_id,
                    'title': story.get('title', ''),
                    'score': story.get('score', 0),
                    'url': story.get('url', f"https://news.ycombinator.com/item?id={story_id}"),
                    'by': story.get('by', ''),
                })
        
        time.sleep(0.1)  # Rate limiting
    
    log_verbose(f"Hacker News: {len(results)} relevant stories", verbose)
    return results

# ============================================================================
# REPORT GENERATION
# ============================================================================

def generate_markdown_report(
    items: Dict[str, List[Tuple[Dict, int, List[str]]]],
    stats: Dict[str, int],
    output_file: Path
):
    """Generate markdown report."""
    
    # Categorize by score
    critical = []
    notable = []
    info = []
    
    for source, source_items in items.items():
        for item, score, matches in source_items:
            if score >= 60:
                critical.append((source, item, score, matches))
            elif score >= 30:
                notable.append((source, item, score, matches))
            elif score >= 10:
                info.append((source, item, score, matches))
    
    # Sort by score (descending)
    critical.sort(key=lambda x: x[2], reverse=True)
    notable.sort(key=lambda x: x[2], reverse=True)
    info.sort(key=lambda x: x[2], reverse=True)
    
    # Build markdown
    today = datetime.now().strftime("%Y-%m-%d")
    lines = [
        f"# Capability Radar — {today}",
        f"> Scanned: {stats['github']} GitHub repos, {stats['hf']} HuggingFace models, "
        f"{stats['clawhub']} ClawHub skills, {stats['hn']} HN stories",
        f"> New items: {len(critical) + len(notable) + len(info)} "
        f"({len(critical)} critical, {len(notable)} notable, {len(info)} info)",
        "",
    ]
    
    # Critical items
    if critical:
        lines.append("## 🔴 Critical (Score ≥ 60)")
        lines.append("")
        for source, item, score, matches in critical:
            lines.extend(format_item_markdown(source, item, score, matches))
            lines.append("")
    
    # Notable items
    if notable:
        lines.append("## 🟡 Notable (Score 30-59)")
        lines.append("")
        for source, item, score, matches in notable:
            lines.extend(format_item_markdown(source, item, score, matches))
            lines.append("")
    
    # Info items
    if info:
        lines.append("## 🟢 Info (Score 10-29)")
        lines.append("")
        for source, item, score, matches in info:
            lines.extend(format_item_markdown(source, item, score, matches))
            lines.append("")
    
    # Write report
    output_file.parent.mkdir(parents=True, exist_ok=True)
    with open(output_file, 'w') as f:
        f.write('\n'.join(lines))

def format_item_markdown(source: str, item: Dict, score: int, matches: List[str]) -> List[str]:
    """Format a single item for markdown output."""
    lines = []
    
    if source == "github":
        name = item['full_name']
        url = item['html_url']
        desc = item.get('description', 'No description')
        stars = item['stargazers_count']
        lang = item.get('language', 'Unknown')
        topics = ', '.join(item.get('topics', [])[:5])
        
        lines.append(f"### [{name}]({url}) ⭐{stars} — Score: {score}")
        lines.append(f"> {desc}")
        lines.append(f"> **Why:** Matches: {', '.join(matches)}")
        lines.append(f"> **Language:** {lang} | **Topics:** {topics}")
    
    elif source == "hf":
        model_id = item['modelId']
        url = f"https://huggingface.co/{model_id}"
        pipeline = item.get('pipeline_tag', 'unknown')
        downloads = item.get('downloads', 0)
        
        lines.append(f"### [{model_id}]({url}) — Score: {score}")
        lines.append(f"> **Pipeline:** {pipeline} | **Downloads:** {downloads:,}")
        lines.append(f"> **Why:** Matches: {', '.join(matches)}")
    
    elif source == "clawhub":
        slug = item['slug']
        name = item.get('name', slug)
        summary = item.get('summary', 'No summary')
        
        lines.append(f"### {name} — Score: {score}")
        lines.append(f"> {summary}")
        lines.append(f"> **Why:** Matches: {', '.join(matches)}")
    
    elif source == "hn":
        title = item['title']
        url = item['url']
        score_hn = item['score']
        
        lines.append(f"### [{title}]({url}) — Score: {score} (HN: {score_hn})")
        lines.append(f"> **Why:** Matches: {', '.join(matches)}")
    
    return lines

def generate_json_report(
    items: Dict[str, List[Tuple[Dict, int, List[str]]]],
    stats: Dict[str, int]
) -> str:
    """Generate JSON report."""
    
    output = {
        "date": datetime.now().strftime("%Y-%m-%d"),
        "stats": stats,
        "items": {}
    }
    
    for source, source_items in items.items():
        output["items"][source] = []
        for item, score, matches in source_items:
            if score >= 10:  # Only include scored items
                output["items"][source].append({
                    **item,
                    "score": score,
                    "matches": matches
                })
    
    return json.dumps(output, indent=2)

# ============================================================================
# MAIN
# ============================================================================

def main():
    parser = argparse.ArgumentParser(
        description="Capability Radar - Discover new tools, libraries, and skills"
    )
    parser.add_argument('--weekly', action='store_true',
                        help='Search last 7 days instead of 24h')
    parser.add_argument('--json', action='store_true',
                        help='Output JSON instead of markdown')
    parser.add_argument('--no-save', action='store_true',
                        help="Don't update seen.json (dry run)")
    parser.add_argument('--verbose', action='store_true',
                        help='Print progress to stderr')
    
    args = parser.parse_args()
    
    days = 7 if args.weekly else 1
    
    # Load state
    seen = load_seen()
    seen = prune_seen(seen)
    
    # Track stats and failures
    stats = {"github": 0, "hf": 0, "clawhub": 0, "hn": 0}
    failures = []
    
    # Fetch from all sources
    new_items = {
        "github": [],
        "hf": [],
        "clawhub": [],
        "hn": []
    }
    
    # GitHub
    try:
        github_repos = fetch_github(days, args.verbose)
        stats["github"] = len(github_repos)
        
        for repo in github_repos:
            repo_key = repo['full_name']
            if repo_key not in seen["github"]:
                score, matches = calculate_score(repo, "github")
                if score >= 10:
                    new_items["github"].append((repo, score, matches))
                    if not args.no_save:
                        seen["github"][repo_key] = datetime.now().strftime("%Y-%m-%d")
    except Exception as e:
        failures.append(f"GitHub: {str(e)}")
        log_verbose(f"GitHub fetch failed: {e}", args.verbose)
    
    # HuggingFace
    try:
        hf_models = fetch_huggingface(args.verbose)
        stats["hf"] = len(hf_models)
        
        for model in hf_models:
            model_key = model['modelId']
            if model_key not in seen["hf"]:
                score, matches = calculate_score(model, "hf")
                if score >= 10:
                    new_items["hf"].append((model, score, matches))
                    if not args.no_save:
                        seen["hf"][model_key] = datetime.now().strftime("%Y-%m-%d")
    except Exception as e:
        failures.append(f"HuggingFace: {str(e)}")
        log_verbose(f"HuggingFace fetch failed: {e}", args.verbose)
    
    # ClawHub
    try:
        clawhub_skills = fetch_clawhub(args.verbose)
        stats["clawhub"] = len(clawhub_skills)
        
        for skill in clawhub_skills:
            skill_key = skill['slug']
            if skill_key not in seen["clawhub"]:
                score, matches = calculate_score(skill, "clawhub")
                if score >= 10:
                    new_items["clawhub"].append((skill, score, matches))
                    if not args.no_save:
                        seen["clawhub"][skill_key] = datetime.now().strftime("%Y-%m-%d")
    except Exception as e:
        failures.append(f"ClawHub: {str(e)}")
        log_verbose(f"ClawHub fetch failed: {e}", args.verbose)
    
    # Hacker News
    try:
        hn_stories = fetch_hackernews(args.verbose)
        stats["hn"] = len(hn_stories)
        
        for story in hn_stories:
            story_key = str(story['id'])
            if story_key not in seen["hn"]:
                score, matches = calculate_score(story, "hn")
                if score >= 10:
                    new_items["hn"].append((story, score, matches))
                    if not args.no_save:
                        seen["hn"][story_key] = datetime.now().strftime("%Y-%m-%d")
    except Exception as e:
        failures.append(f"Hacker News: {str(e)}")
        log_verbose(f"Hacker News fetch failed: {e}", args.verbose)
    
    # Check if all sources failed
    if len(failures) == 4:
        print("ERROR: All data sources failed", file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        sys.exit(1)
    
    # Save state
    if not args.no_save:
        save_seen(seen)
    
    # Count by tier
    critical_count = sum(1 for source_items in new_items.values()
                         for _, score, _ in source_items if score >= 60)
    notable_count = sum(1 for source_items in new_items.values()
                        for _, score, _ in source_items if 30 <= score < 60)
    info_count = sum(1 for source_items in new_items.values()
                     for _, score, _ in source_items if 10 <= score < 30)
    total_new = critical_count + notable_count + info_count
    
    # Generate output
    if args.json:
        print(generate_json_report(new_items, stats))
    else:
        # Generate markdown report
        today = datetime.now().strftime("%Y-%m-%d")
        report_file = RADAR_DIR / f"{today}.md"
        generate_markdown_report(new_items, stats, report_file)
        
        # Print summary to stdout
        print(f"Capability Radar: {critical_count} critical, {notable_count} notable, "
              f"{info_count} info ({total_new} new items)")
        
        if critical_count > 0:
            print("\nCritical items:")
            for source, source_items in new_items.items():
                for item, score, _ in source_items:
                    if score >= 60:
                        if source == "github":
                            print(f"  - {item['full_name']} (⭐{item['stargazers_count']})")
                        elif source == "hf":
                            print(f"  - {item['modelId']}")
                        elif source == "clawhub":
                            print(f"  - {item['name']}")
                        elif source == "hn":
                            print(f"  - {item['title']}")
        
        print(f"\nReport saved to: {report_file}")

if __name__ == "__main__":
    main()
