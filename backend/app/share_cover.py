from io import BytesIO
from math import ceil, sqrt

from fastapi import HTTPException
from PIL import Image, ImageColor, ImageDraw, ImageOps
from sqlalchemy import and_, or_, select

from .models import Child, DisplayPreview, Media, MediaChild, MediaFile, TimelineFolder
from .storage import STORAGE_ERRORS
from .visibility import sharing_visibility


def batch_cover_profiles(shared_media):
    linked_profiles = select(MediaChild.child_id).where(
        MediaChild.media_id.in_(shared_media.with_only_columns(Media.id)),
    )
    return select(Child).where(
        Child.id.in_(linked_profiles), Child.status != "deleted", Child.profile_type.in_(("child", "person")),
    ).order_by(Child.sort_order, Child.id)


def selected_cover_profiles(profiles):
    ordered = sorted(profiles, key=lambda profile: (profile.sort_order, profile.id))
    return [profile for profile in ordered if profile.avatar_media_id][:9]


def public_avatar_visibility():
    folders = select(TimelineFolder.id).where(
        TimelineFolder.status == "active", sharing_visibility(TimelineFolder),
    ).correlate(None)
    return and_(
        Media.status == "active", Media.media_type == "photo", sharing_visibility(Media),
        or_(Media.folder_id.is_(None), Media.folder_id.in_(folders)),
    )


def group_cover(db, storage, profiles, *, show_placeholders=False):
    avatar_ids = {p.avatar_media_id for p in profiles if p.avatar_media_id is not None}
    rows = db.execute(
        select(MediaFile, DisplayPreview)
        .join(Media, Media.id == MediaFile.media_id)
        .outerjoin(DisplayPreview, DisplayPreview.sha256 == MediaFile.sha256)
        .where(
            Media.id.in_(avatar_ids),
            public_avatar_visibility(),
            MediaFile.file_role == "original",
            MediaFile.upload_status == "complete",
        )
    )
    files = {file.media_id: (file, preview) for file, preview in rows}
    images = []
    for profile in profiles:
        source = files.get(profile.avatar_media_id)
        if source is not None:
            try:
                data = storage.read_thumbnail(*source)
                with Image.open(BytesIO(data)) as image:
                    if image.width * image.height <= 1024 * 1024:
                        portrait = ImageOps.exif_transpose(image).convert("RGBA")
                        portrait.thumbnail((360, 360), Image.Resampling.LANCZOS)
                        images.append(portrait)
                        continue
            except (HTTPException, *STORAGE_ERRORS, OSError, Image.DecompressionBombError):
                pass
        if show_placeholders:
            images.append(profile_placeholder(profile.theme_color))
    return compose_group_cover(images) if images else None


def profile_placeholder(theme_color):
    try:
        color = ImageColor.getrgb(theme_color)
    except ValueError:
        color = (99, 116, 137)
    image = Image.new("RGBA", (128, 128), "#f3f4f6")
    draw = ImageDraw.Draw(image)
    draw.ellipse((45, 24, 83, 62), fill=color)
    draw.rounded_rectangle((30, 70, 98, 111), radius=19, fill=color)
    return image


def compose_group_cover(images):
    margin, gap = 12, 6
    count = len(images)
    columns = ceil(sqrt(count))
    size = max(360, 2 * margin + columns * 22 + (columns - 1) * gap)
    complete_rows, remainder = divmod(count, columns)
    rows = ([remainder] if remainder else []) + [columns] * complete_rows
    tile = (size - 2 * margin - gap * (columns - 1)) // columns
    canvas = Image.new("RGB", (size, size), "#e8eaed")
    y = (size - len(rows) * tile - (len(rows) - 1) * gap) // 2
    index = 0
    for length in rows:
        x = (size - length * tile - (length - 1) * gap) // 2
        for _ in range(length):
            image = ImageOps.fit(images[index], (tile, tile), method=Image.Resampling.LANCZOS)
            canvas.paste(image, (x, y), image)
            index += 1
            x += tile + gap
        y += tile + gap
    output = BytesIO()
    canvas.save(output, format="PNG", optimize=True)
    return output.getvalue()
