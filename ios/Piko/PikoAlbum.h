// Downloads into Photos (PikoAlbum.m): the album (VID_SUBFOLDER) and the file names (VID_NATIVE_DOWNLOADER_FILENAME).
#pragma once
#import <Photos/Photos.h>

/// The album downloads go into, or nil (no name set, or no full Photos access).
FOUNDATION_EXPORT PHAssetCollection *PikoDownloadAlbum(void);
/// A Piko download started from this post (X's status view model): the files it brings are named after it.
FOUNDATION_EXPORT void PikoDownloadFrom(id viewModel);
/// The file moved to its name from the setting (index of count files of the post), or the file as it is.
FOUNDATION_EXPORT NSURL *PikoDownloadNamed(NSURL *file, NSUInteger index, NSUInteger count);
