#!/bin/bash
# Copyright (c) FredrikNo7
# SPDX-License-Identifier: GPL-3.0-only

# README
# -------
# IntegrityThumb is a Bash shell script that creates a contact-sheet thumbnail
# for one or more video files, or for all supported videos in a folder.
#
# In generation mode (-g), the script extracts 72 frames and arranges them as
# a 6-column x 12-row horizontal contact sheet or a 12-column x 6-row vertical
# contact sheet. The resulting JPG is named after the video and includes the
# IntegrityThumb filename, processing details, and an MD5 hash in its metadata
# and visible text. The MD5 hash identifies the exact state of the source video.
#
# In verification mode (-v), the script reads the stored MD5 hash from each JPG,
# calculates a fresh MD5 hash for the corresponding video file, and reports
# whether they match. A mismatch creates a ".corrupt" file beside the video.
#
# Usage:
#   integritythumb.sh [-g | -v] <folder_path | file_path1 file_path2 ...>
#
# Options:
#   -g  Generate thumbnails and embed the source video's MD5 hash.
#   -v  Verify videos against the MD5 hashes stored in their JPG thumbnails.
#   -h  Display command help.
#
# Examples:
#   integritythumb.sh -g /path/to/videos
#   integritythumb.sh -g video1.mp4 video2.mkv
#   integritythumb.sh -v /path/to/videos
#   integritythumb.sh -v video1.mp4 video2.mkv
#
# Supported video extensions:
#   mp4, wmv, mpg, mkv, avi, m4v, mov, flv, mpeg, webm, vob
#
# Thumbnails are written beside their source videos as "<video-name>.jpg".
# Verification expects a same-named JPG for the video in that location.
# During generation, a "<video-name>.prc" marker is created beside each video.
# Other runs that see this marker skip that video; it is intended to coordinate
# generation when multiple computers process the same folder. This is a basic
# marker rather than an atomic lock, so simultaneous starts can still race.
# Markers are normally removed when processing finishes, but may remain after
# an interruption or failure. Remove a stale marker only when no run is active.
#
# To stop generation gracefully, create an empty file named "stop_signal" in
# the same directory as this script (for example: touch /path/to/script/stop_signal).
# It is checked before each video, so the current video finishes before the
# script exits. Remove the file before a later run.
#
# Dependencies:
#   - Bash, for running the script.
#   - FFmpeg (ffmpeg and ffprobe), for video probing and frame extraction.
#   - MediaInfo (mediainfo), for video dimensions and frame rate.
#   - ImageMagick (magick), for adding text to the thumbnail.
#   - Noto Sans Mono, required by ImageMagick as "Noto-Sans-Mono-Regular".
#   - ExifTool (exiftool), for reading and writing JPG metadata.
#   - GNU parallel, for parallel verification.
#   - bc, GNU awk, grep, and standard GNU utilities (including coreutils and
#     findutils), for hashing, calculations, file handling, and searching.
#
# Generation, including thumbnail creation and hash storage, runs sequentially.
# Only verification (-v) uses parallel workers: it reads video/JPG data and
# calculates and compares hashes using 6 workers by default. Adjust THREADS
# near the top of this script to suit your CPU and storage speed.
#
# Log entries are printed to the terminal and appended to a file beside this
# script named "thumbnail.<COMPUTER_NAME>.log". Each entry includes a timestamp
# and the computer name. Example output (home directory and host masked):
#   [2026-12-20 21:26:55][<COMPUTER_NAME>] ⏳ Processing 🎞️ 25 fps 🎬 <HOME>/Videos/sample.mp4
#   [2026-12-20 21:27:12][<COMPUTER_NAME>] ✅ Thumbnails done ⚡ 40.2 MB/s 🖼️ <HOME>/Videos/sample.jpg
#   [2026-12-20 21:27:14][<COMPUTER_NAME>] ☑️ MD5 hash done ⚡ 995.24 MB/s 🔢 <MD5_HASH>
#   [2026-12-20 21:27:14][<COMPUTER_NAME>] 🎉 Done 0h 0m 18s 👆 Selected files
#   [2026-12-20 21:30:42][<COMPUTER_NAME>] ✅ Verified OK ⚡ 1000.06 MB/s 🎬 sample.mp4
#
# Arch Linux installation:
#   sudo pacman -S --needed bc coreutils findutils gawk grep \
#     noto-fonts parallel mediainfo perl-image-exiftool imagemagick ffmpeg
# ffprobe is included with ffmpeg. Arch packages ExifTool as
# perl-image-exiftool; ImageMagick provides the "magick" command. The
# noto-fonts package provides the required Noto Sans Mono font.

LOGFOLDER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOGFILE="$LOGFOLDER/thumbnail"
export LOGFILE
horizontalvideorows=12
horizontalvideocolumns=6
verticalvideorows=6
verticalvideocolumns=12
total_tiles=72
total_start_time=$(date +%s%N)
THREADS=6
machine_name=$(hostname)
debug_enabled=false  # Set to true to enable debug logging
# Function to log messages to both terminal and log file
logformatted() {
    timestamp=$(date +"%Y-%m-%d %H:%M:%S")
    # Ensure consistent column spacing
    formatted_message=$(printf "%-20s %-12s %s" "$1" "$2" "$3")
    echo -e "[$timestamp][$machine_name] $formatted_message"
    echo -e "[$timestamp][$machine_name] $formatted_message" >> "$LOGFILE.$machine_name.log"
}
logformattedsmall() {
    timestamp=$(date +"%Y-%m-%d %H:%M:%S")
    # Ensure consistent column spacing
    formatted_message_small=$(printf "%-21s %s" "$1" "$2")
    echo -e "[$timestamp][$machine_name] $formatted_message_small"
    echo -e "[$timestamp][$machine_name] $formatted_message_small" >> "$LOGFILE.$machine_name.log"
}
log() {
    timestamp=$(date +"%Y-%m-%d %H:%M:%S")
    echo -e "[$timestamp][$machine_name] $1"
    echo -e "[$timestamp][$machine_name] $1" >> "$LOGFILE.$machine_name.log"
}
logdebug() {
	if [ "$debug_enabled" = true ]; then
		timestamp=$(date +"%Y-%m-%d %H:%M:%S")
		echo -e "[$timestamp][$machine_name][DEBUG] $1"
		echo -e "[$timestamp][$machine_name][DEBUG] $1" >> "$LOGFILE.$machine_name.log"
	fi
}
logDoneStats() {
   total_end_time=$(date +%s%N)
   total_duration=$((total_end_time - total_start_time))
   total_duration_sec=$((total_duration / 1000000000))  # Convert nanoseconds to seconds
   hours=$((total_duration_sec / 3600))
   minutes=$(((total_duration_sec % 3600) / 60))
   seconds=$((total_duration_sec % 60))
   if [[ -d "$folder_path" ]]; then
     end_print_text="📁 $folder_path"
   elif [[ -f "$folder_path" ]]; then
     end_print_text="👆 Selected files"
   else
     end_print_text="Error"
   fi
   logformattedsmall "🎉 Done ${hours}h ${minutes}m ${seconds}s" "$end_print_text"
}
printHelpMessage() {
    echo "Usage: integritythumb.sh [-g | -v] <folder_path | file_path1 file_path2 ...>"
    echo
    echo "Options:"
    echo "  -g        Generate thumbnails for video files and store MD5 value of video file in JPG"
    echo "  -v        Validate MD5 stored in JPG for corresponding video files path(s) for correctness."
    echo
    echo "Arguments:"
    echo "  <folder_path>      Path to a directory to process."
    echo "  <file_paths>       One or more file paths to process."
    echo
    echo "Examples:"
    echo "  integritythumb.sh -g /path/to/folder"
    echo "  integritythumb.sh -v video1.jpg video2.jpg"
}
processVideoFile() {
    already_being_processed="${video_file%.*}.prc"
	if [[ -f "$already_being_processed" ]]; then
		log "🏁 Thumbnail already being processed by other machine"
		return 1
	fi

    output_thumbnail="${video_file%.*}.jpg"
    logdebug "absolute output file $output_thumbnail"
    # Check if a thumbnail already exists
    if [[ -f "$output_thumbnail" ]]; then
        stored_md5=$(exiftool "$output_thumbnail" | grep -oP "MD5: \K[0-9a-f]{32}")
		logdebug "stored_md5 value:  $stored_md5"
        if [[ -n "$stored_md5" ]]; then
			relative_output_path="${output_thumbnail#$folder_path/}"
			[[ "$relative_output_path" != /* ]] && relative_output_path="/$relative_output_path"
            logformatted "🏁 Thumbnail exists 🖥️" "JPG" "🖼️ $relative_output_path"
            return 1
        else
			# Rename existing thumbnail that does not contain a MD5 value
            new_thumbnail_name="${video_file%.*}.jpeg"
            if [[ -f "$new_thumbnail_name" ]]; then
                timestampfilefriendly=$(date +"%Y-%m-%d_%H_%M_%S")
                new_thumbnail_name="${video_file%.*}.$timestampfilefriendly.jpeg"
            fi
            mv -- "$output_thumbnail" "$new_thumbnail_name"
            relative_new_thumb_path="${new_thumbnail_name#$folder_path/}"
            logformatted "➡ Renamed image    🖥️" "JPG" "🏞️ $relative_new_thumb_path"
        fi
    fi
	touch "$already_being_processed"
    # Get video duration
    duration=$(ffprobe -i "$video_file" -show_entries format=duration -v quiet -of csv="p=0")
    if [[ -z "$duration" || "$duration" == "N/A" ]]; then
        log "⚠️ ERROR: Could not determine duration for $video_file."
        continue
    fi
    if LC_ALL=C awk -v duration="$duration" 'BEGIN { exit !(duration < 4) }'; then
        log "⏭️ Skipping video shorter than 4 seconds: $video_file ($duration seconds)"
        rm -- "$already_being_processed"
        return 1
    fi
    logdebug "duration=$duration"
    # Get video file size in MB
    video_file_size=$(awk "BEGIN {print $(stat -c %s "$video_file") / 1024 / 1024}")
    logdebug "video file size=$video_file_size"
    # Get FPS from mediainfo
    fps=$(mediainfo --Inform="Video;%FrameRate%" "$video_file")
    # Calculate frame screenshot rate
    logdebug "total_tiles=$total_tiles"
    frame_screenshot_rate=$(gawk "BEGIN {print int(($duration / $total_tiles) * $fps + 0.5)}")
    logdebug "frame_screenshot_rate $frame_screenshot_rate"
    default_tile_width=640
    read width height <<< $(mediainfo --Inform="Video;%Width% %Height%" "$video_file")
    aspect_ratio=$(gawk "BEGIN {print $width / $height}")
    logdebug "aspect_ratio=$aspect_ratio"
    if awk "BEGIN {exit !($aspect_ratio < 1)}"; then
        logdebug "vertical video layout"
        # Flip grid layout and reduce tile width
        columns=$verticalvideocolumns
        rows=$verticalvideorows
        tile_width=$(gawk "BEGIN {print $default_tile_width / 2}")
    else
        logdebug "horizontal video layout"
        tile_width=$default_tile_width
        columns=$horizontalvideocolumns
        rows=$horizontalvideorows
    fi
    tile_height=$(gawk "BEGIN {print $tile_width / $aspect_ratio}")
    logdebug "tile_height=$tile_height"
	tile_height_rounded=$(LC_NUMERIC=C printf "%.0f" "$tile_height")
    logdebug "tile_height_rounded=$tile_height_rounded"
    tile_width_rounded=$(LC_NUMERIC=C printf "%.0f" "$tile_width")
    logdebug "tile_width_rounded=$tile_width_rounded"
    ffmpeg_command="ffmpeg -loglevel quiet -n -ss 00:00:04 -i \"$video_file\" -fps_mode vfr -qscale:v 2 -frames:v 1 -vf \"select=not(mod(n\,$frame_screenshot_rate)),scale=${tile_width_rounded}:${tile_height_rounded},tile=${columns}x${rows},pad=iw+00:ih+120:00:120:black\"   \"$output_thumbnail\""
    logdebug "Executing: $ffmpeg_command"
    start_time=$(date +%s)
    video_filename=$(basename "$video_file")
    logdebug "video_filename=$video_filename"
    relative_video_path="${video_file#$folder_path/}"
    logdebug "folder_path=$folder_path"
    STOPFILE="$(dirname "$0")/stop_signal"
    if [[ -f "$STOPFILE" ]]; then
        log "⛔ Stop file detected. Exiting gracefully."
		log "remove already_being_processed=$already_being_processed"
        rm "$already_being_processed"
        logDoneStats
        exit 0
    fi
    logformatted "⏳ Processing       🎞️" "$fps fps" "🎬 $relative_video_path"
    # Run the command
    eval "$ffmpeg_command"
    end_time=$(date +%s)
    processing_time=$((end_time - start_time))
    if [[ "$processing_time" -gt 0 ]]; then
        processing_speed=$(awk "BEGIN {printf \"%.1f\", $video_file_size / $processing_time}")
        speed_message="$processing_speed MB/s"
    else
       speed_message="fast"
    fi
    # Generate MD5 and copy the modified timestamp from video to thumbnail
    if [[ -f "$output_thumbnail" ]]; then
        relative_output_path="${output_thumbnail#$folder_path/}"
        logformatted "✅ Thumbnails done  ⚡" "$speed_message" "🖼️ $relative_output_path"
        start_time=$(date +%s%N)
        md5_hash=$(md5sum "$video_file" | awk '{print $1}')
        end_time=$(date +%s%N)
        md5_duration=$((end_time - start_time))
        if [[ "$md5_duration" -gt 0 ]]; then
            # Convert nanoseconds to seconds
            md5_duration_sec=$(echo "scale=6; $md5_duration / 1000000000" | bc)
            md5_speed=$(echo "scale=2; $video_file_size / $md5_duration_sec" | bc)
        else
            md5_speed="N/A"  # Avoid division by zero in rare cases
        fi
        base_video_filename=$(basename "$video_file")
        filename_length=${#base_video_filename}
		logdebug "file name length = $filename_length for $base_video_filename"
		if [ "$filename_length" -lt 160 ]; then
            font_size_video=40
            first_offset="+0+10"
        elif [ "$filename_length" -ge 160 ] && [ "$filename_length" -le 165 ]; then
            font_size_video=38
            first_offset="+0+10"
        elif [ "$filename_length" -ge 166 ] && [ "$filename_length" -le 190 ]; then
            font_size_video=33
            first_offset="+0+10"
        elif [ "$filename_length" -ge 191 ] && [ "$filename_length" -le 220 ]; then
            font_size_video=29
            first_offset="+0+10"
        else
            font_size_video=25
            first_offset="+0+10"
        fi
        logdebug "using video fontsize of $font_size_video"

        font_size_meta=40

        # Overlay video filename and MD5 hash text at the top of the image
        magick -quiet "$output_thumbnail" -font "Noto-Sans-Mono-Regular" -gravity North -pointsize "$font_size_video" -fill white -annotate "$first_offset" "$(basename "$video_file")" -gravity North -pointsize "$font_size_meta" -fill white -annotate +0+65 "fps: $fps | MD5: $md5_hash" "$output_thumbnail"
        # Metadata to include in jpg fields
        md5_text="MD5: $md5_hash"
		processing_date=$(date +'%Y-%m-%d %H:%M')
        processed_text="Processed by IntegrityThumb on: $processing_date"
		program_name="IntegrityThumb"
        # Generate a temporary filename (first 25 chars + timestamp) to handle really long filenames
        timestamp=$(date +%s%N)
        truncated_filename=$(echo "$video_filename" | cut -c1-25)
        temporary_thumbnail_filename="${truncated_filename}_${timestamp}.jpg"
        logdebug "temporary_thumbnail_filename=$temporary_thumbnail_filename"
        logdebug "output_thumbnail=$output_thumbnail"
        cp "$output_thumbnail" -- "$temporary_thumbnail_filename"
        sleep 0.1
        # Embed video filename, MD5 hash and processed text as metadata using ExifTool
        exiftool -q -overwrite_original -Keywords="$md5_text" -XMP-dc:Subject="$video_filename" -Comment="$processed_text" -Software="$program_name" -XPAuthor="IT@$processing_date" -- "$temporary_thumbnail_filename"
        # move back short filename to original long filename
        mv -- "$temporary_thumbnail_filename" "$output_thumbnail"
		# update timestamp of thumbnail to the same as the video file
        original_mtime=$(stat -c %y "$video_file")
        touch -d "$original_mtime" "$output_thumbnail"
        logformatted "☑️ MD5 hash done    ⚡" "$md5_speed MB/s" "🔢 $md5_hash"
   fi
   rm "$already_being_processed"
}
verify_file() {
	local thread_id="$1"
    local jpg_file="$2"
	logdebug "jpg_file=$jpg_file"
	logdebug "thread_id $thread_id"
	logdebug "[🖳$machine_name🧵$thread_id]"
    video_file=""
    video_extensions=("mp4" "wmv" "mpg" "mkv" "avi" "m4v" "mov" "flv" "mpeg" "webm" "vob")
    # Loop through extensions to find a matching video file
    for ext in "${video_extensions[@]}"; do
        potential_file="${jpg_file%.jpg}.$ext"
        if [[ -f "$potential_file" ]]; then
            video_file="$potential_file"
            break  # Stop searching once a match is found
        fi
    done
    jpg_only_filename=$(basename "$jpg_file")
    video_only_filename=$(basename "$video_file")
    # Check if a video file was found
    if [[ -n "$video_file" ]]; then
        video_file_size=$(du -m "$video_file" | awk '{print $1}')
        logdebug "video file size=$video_file_size"
        start_time=$(date +%s%N)
        actual_md5=$(md5sum "$video_file" | awk '{print $1}')
        end_time=$(date +%s%N)
        md5_duration=$((end_time - start_time))
        if [[ "$md5_duration" -gt 0 ]]; then
            # Convert nanoseconds to seconds
            md5_duration_sec=$(echo "scale=6; $md5_duration / 1000000000" | bc)
            md5_speed=$(echo "scale=2; $video_file_size / $md5_duration_sec" | bc)
        else
            md5_speed="N/A"  # Avoid division by zero in rare cases
        fi
        stored_md5=$(exiftool "$jpg_file" | grep -oP "MD5: \K[0-9a-f]{32}")
        # Compare hashes
        if [[ -n "$stored_md5" ]]; then
            if [[ "$actual_md5" == "$stored_md5" ]]; then
                logformatted "✅ Verified OK      ⚡" "$md5_speed MB/s" "🎬 $video_only_filename"
            else
                logformatted "❌ MISMATCH corrupt ⚡" "$md5_speed MB/s" "🎬 $video_only_filename"
                logdebug "Stored MD5:  $stored_md5"
                logdebug "Actual MD5:  $actual_md5"
                # Create an empty ".corrupt" file to indicate problem
                corrupt_file="${video_file}.corrupt"
                touch "$corrupt_file"
            fi
        else
            log "⚠ WARNING: No stored MD5 found in metadata for $jpg_file"
        fi
    else
        log "⚠️ No video file    🖼️ $jpg_only_filename"
    fi
}
# Default values
generate=false
verify=false
# Parse command-line flags
while getopts "gvh" opt; do
  case $opt in
    g) generate=true ;;  # Enable generate mode
    v) verify=true ;;    # Enable verify mode
    h) printHelpMessage
       exit 0 ;;
    *) echo "Invalid option flag, use -h to see available option flags"; exit 1 ;;
  esac
done
# Shift off the flags so $1 refers to folder_path
shift $((OPTIND - 1))
folder_path="$1"
# Validate folder path
if [[ -z "$folder_path" ]]; then
  echo "Error: No folder path provided!"
  printHelpMessage
  exit 1
fi
# Determine if input is a file or folder
if [[ -d "$folder_path" ]]; then
  is_folder=true
elif [[ -f "$folder_path" ]]; then
  is_folder=false
else
  echo "Error: The provided path does not exist or is invalid."
  exit 1
fi
logdebug "is folder=$is_folder"
# Perform operations based on selected flags
if $generate; then
   if $is_folder; then
   logformattedsmall "🚀 Generating..." "📁 $folder_path"
   # Define an array to store video file paths
   declare -a video_files=()
   # Collect all video files before processing
   while IFS= read -r video_file; do
     video_files+=("$(realpath "$video_file")")
   done < <(find "$folder_path" -type f \( -iname "*.mp4" -o -iname "*.wmv" -o -iname "*.mpg" -o -iname "*.mkv" -o -iname "*.avi" -o -iname "*.m4v" -o -iname "*.mov" -o -iname "*.flv" -o -iname "*.mpeg" -o -iname "*.webm" -o -iname "*.vob" \))
   # Loop through all video files in the folder
   for video_file in "${video_files[@]}"; do
      processVideoFile $video_file || continue
   done
   logDoneStats
   else
      # Selected file(s)
      for video_file in "$@"; do
         if [[ -f "$video_file" ]]; then
           processVideoFile $video_file || continue
         else
            log "⚠️ '$video_file' is not valid"
         fi
      done
      logDoneStats
   fi
fi
if $verify; then
   if $is_folder; then
      logformattedsmall "🚀 Verifying..." "📁 $folder_path"
      export -f verify_file
      export -f log
      export -f logformattedsmall
      export -f logformatted
	  export -f logdebug
      export machine_name
	  export debug_enabled
      thread_count=$(nproc)  # Get available CPU cores
      log "Starting $THREADS threads on cpu with $thread_count cores"
      # Find all JPG files in the folder
	  find "$folder_path" -type f -name "*.jpg" | parallel --jobs "$THREADS" verify_file {%} {}
      logDoneStats
   else
    log "Verifying file(s) specified..."
    export -f verify_file
    export -f log
    export -f logformattedsmall
    export -f logformatted
	export -f logdebug
	export machine_name
	export debug_enabled
	parallel -j "$THREADS" verify_file {%} {} ::: "$@"
    logDoneStats
   fi
fi
