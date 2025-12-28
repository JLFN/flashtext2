# FlashText2

[![PyPI Version](https://badge.fury.io/py/flashtext2.svg)](https://pypi.org/project/flashtext2)
[![Supported Python Versions](https://img.shields.io/pypi/pyversions/flashtext2.svg?color=%2334D058)](https://pypi.org/project/flashtext2)
[![Downloads](https://static.pepy.tech/badge/flashtext2)](https://pepy.tech/project/flashtext2)
[![Monthly Downloads](https://static.pepy.tech/badge/flashtext2/month)](https://pepy.tech/project/flashtext2)

## Overview

FlashText2 is a high-performance library for fast keyword extraction and replacement, optimized for production use. It provides orders of magnitude better performance compared to regular expressions for keyword-based text processing operations.

## Installation

```bash
pip install flashtext2
```

## Key Features

### Performance Optimization

FlashText2 has been completely rewritten in Rust, resulting in approximately 2-4x faster performance compared to the original FlashText library. The implementation leverages native code compilation for optimal execution speed.

### Unicode Standard Compliance

The library implements **Unicode Standard Annex 29** for text segmentation, ensuring compatibility with all languages and scripts. This approach replaces the arbitrary regex patterns used in the original implementation (`[A-Za-z0-9_]+`) with standards-compliant tokenization.

### Unicode Case Folding

FlashText2 uses **Unicode case folding** as defined in the W3C Character Model for case-insensitive matching, providing accurate character normalization according to international standards rather than simple lowercase conversion.

### Type Safety

The complete API surface is fully type-hinted, enabling better IDE support, static analysis, and improved developer experience.

## Usage

### Keyword Extraction

```python
from flashtext2 import KeywordProcessor

kp = KeywordProcessor(case_sensitive=False)

kp.add_keyword('Python')
kp.add_keyword('flashtext')
kp.add_keyword('program')

text = "I love programming in Python and using the flashtext library."

keywords_found = kp.extract_keywords(text)
print(keywords_found)
# Output: ['Python', 'flashtext']

keywords_found = kp.extract_keywords_with_span(text)
print(keywords_found)
# Output: [('Python', 22, 28), ('flashtext', 43, 52)]
```

### Keyword Replacement

```python
from flashtext2 import KeywordProcessor

kp = KeywordProcessor(case_sensitive=False)

kp.add_keyword('Java', 'Python')
kp.add_keyword('regex', 'flashtext')

text = "I love programming in Java and using the regex library."
new_text = kp.replace_keywords(text)

print(new_text)
# Output: "I love programming in Python and using the flashtext library."
```

### Case Sensitivity

```python
from flashtext2 import KeywordProcessor

text = 'abc aBc ABC'

kp = KeywordProcessor(case_sensitive=True)
kp.add_keyword('aBc')

print(kp.extract_keywords(text))
# Output: ['aBc']

kp = KeywordProcessor(case_sensitive=False)
kp.add_keyword('aBc')

print(kp.extract_keywords(text))
# Output: ['aBc', 'aBc', 'aBc']
```

### Overlapping Keywords

When multiple keywords match at the same position, FlashText2 returns the longest matching sequence:

```python
from flashtext2 import KeywordProcessor

kp = KeywordProcessor(case_sensitive=True)
kp.add_keyword('machine')
kp.add_keyword('machine learning')

text = "machine learning is a subset of artificial intelligence"
print(kp.extract_keywords(text))
# Output: ['machine learning']
```

### Unicode Case Folding Example

```python
from flashtext2 import KeywordProcessor

kp = KeywordProcessor(case_sensitive=False)
kp.add_keywords_from_iter(["flour", "Maße", "ᾲ στο διάολο"])

text = "ﬂour, MASSE, ὰι στο διάολο"
print(kp.extract_keywords(text))
# Output: ['flour', 'Maße', 'ᾲ στο διάολο']
```

## Performance Benchmarks

FlashText2 demonstrates significant performance improvements over the original FlashText implementation:

- **Keyword Extraction**: 2-3x faster than FlashText
- **Keyword Extraction with Span Information**: 3-4x faster than FlashText
- **Keyword Replacement**: Up to 10x faster than FlashText

![Extract Keywords Benchmark](extract-keywords-v_1_1_0.png)

The benchmark was conducted with:
- Average keyword length: 6 characters
- Test corpus: 10,000 words (approximately 60,000 characters)
- Multiple iterations for statistical significance

For detailed benchmark code and additional results, refer to the [benchmarks directory](benchmarks/).

## Technical Requirements

- **Python**: 3.13 or higher
- **Rust**: 1.85.0 or higher (for building from source)
- **PyO3**: 0.27.0 or higher (for building from source)

## Building from Source

```bash
# Install maturin
pip install maturin

# Build and install in development mode
maturin develop --release

# Or build wheel
maturin build --release
```

## Roadmap

Future enhancements under consideration:

- Support for multiple string normalization strategies (simple case folding, full case folding, locale-aware folding)
- Performance optimization through reduction of internal allocations
- Extended Unicode support and additional language-specific features

## Credits

This project builds upon the original FlashText algorithm developed by [Vikash Singh](https://github.com/vi3k6i5/). The Rust implementation and Unicode enhancements represent a complete rewrite while maintaining API compatibility with the original design.

## License

MIT License - See [LICENSE](LICENSE) file for details.
