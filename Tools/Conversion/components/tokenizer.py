def merges(model):
    return [" ".join(item) if isinstance(item, list) else item for item in model.get("merges", [])]


def tokenizer_sections(first, second):
    different = []
    for key in sorted(set(first) | set(second)):
        if key == "model":
            left, right = first.get(key, {}), second.get(key, {})
            for field in sorted(set(left) | set(right)):
                same = merges(left) == merges(right) if field == "merges" else left.get(field) == right.get(field)
                if not same:
                    different.append(f"model.{field}")
        elif first.get(key) != second.get(key):
            different.append(key)
    return different
