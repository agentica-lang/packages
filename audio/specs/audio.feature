Feature: Play audio files
  Every scenario but the last plays to the silent output, which takes real time.

  Scenario Outline: A <file> plays to its end, and again from its start
    Then "<file>" of <ms> ms plays to its end twice

    Examples:
      | file             | ms   |
      | tone.mp3         | 1071 |
      | tone.flac        | 1000 |
      | mono 8000 Hz     | 1000 |
      | stereo 96000 Hz  | 1000 |
      | áéñ 日本 🎵.wav | 1000 |
      | no samples       | 0    |

  Scenario Outline: A <file> that is cut in the middle ends
    Then "<file>" cut in the middle plays to its end

    Examples:
      | file           |
      | tone.mp3       |
      | tone.flac      |
      | mono 8000 Hz   |

  Scenario Outline: What is <what> is an error
    Then loading "<what>" is an "<kind>" error

    Examples:
      | what          | kind            |
      | missing       | audio.not_found |
      | a NUL byte    | audio.not_found |
      | an empty file | audio.not_audio |
      | text          | audio.not_audio |
      | a folder      | a folder        |

  Scenario: A paused track moves to the second it is told, and to no other
    Then a paused track of 2 seconds is where these seeks put it:
      | second   | position |
      | 1.5      | 1.5      |
      | -5.0     | 0.0      |
      | 99.0     | 2.0      |
      | NaN      | 2.0      |
      | 0.25     | 0.25     |
      | Infinity | 2.0      |

  Scenario: A seek works while a track plays, near its end and after it
    Then a track of 2 seconds follows its seeks

  Scenario Outline: A seek moves what a <file> plays, not only its position
    Then "<file>" plays on from 0.9 and ends at its end

    Examples:
      | file           |
      | tone.mp3       |
      | tone.flac      |
      | mono 8000 Hz   |

  Scenario: Many quick seeks do not pile up
    Then an MP3 of minutes ends in time after 300 seeks while it plays

  Scenario: The end of a file that does not say its length is known
    Then a FLAC that does not say its length is measured

  Scenario: A seek to a place that cannot be read is an error
    Then a seek past the cut of a FLAC is an "audio.failed" error, and the track goes on

  Scenario: A track goes on without its file
    Then a track whose file is removed plays to its end

  Scenario: Many tracks play at once
    Then 50 tracks play to their end at once

  Scenario: The tracks go on when their output is closed
    Then a track whose output is closed plays to its end

  Scenario: Two tasks use one track
    Then a track that two tasks play, pause and move still plays to its end

  Scenario: A program ends while a track plays
    Given the Agentica program "fixtures/leaves.agc"
    Then the program exits with code 0 within 10000 milliseconds
    And stdout is:
      """
      true

      """

  Scenario: The committed header is the one the block gives
    Given the program argument "../audio.agc"
    And the program argument "--output"
    And the program argument "../native/audio_native.h"
    And the program argument "--check"
    And the Agentica program "../deps/native-gen/cli.agc"
    Then the program exits with code 0 within 25000 milliseconds

  # It runs only where AUDIO_NO_DEVICE says that there is no device: a test never opens a real one.
  Scenario: A system with no sound device
    Then the output of a system with no device is an "audio.no_device" error
