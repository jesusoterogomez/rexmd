import Foundation

/// Encodes kitty graphics protocol commands as escape sequences.
///
/// Transmit and place commands use `q=1` so the terminal only replies on error;
/// deletes use `q=2` so it never replies. Placements always carry `C=1` so the
/// cursor does not move.
public enum Kitty {
  /// Synchronized output (mode 2026): the terminal holds drawing until `endSync`.
  public static let beginSync = "\u{1b}[?2026h", endSync = "\u{1b}[?2026l"

  /// Transmits a 32-bit RGBA image of `width` x `height` pixels from the POSIX
  /// shared memory object named `shmName`.
  public static func transmitShared(id: UInt32, width: Int, height: Int, shmName: String) -> String {
    let payload = Data(shmName.utf8).base64EncodedString()
    return command("a=t,f=32,s=\(width),v=\(height),t=s,i=\(id),q=1", payload: payload)
  }

  /// Moves the cursor to `row` and `column` (1-based), then places the source
  /// rectangle of image `id` there, shifted by `offsetX`/`offsetY` pixels inside the cell.
  public static func place(
    id: UInt32, placement: UInt32, row: Int, column: Int = 1, srcX: Int, srcY: Int, srcW: Int, srcH: Int,
    offsetX: Int, offsetY: Int, z: Int
  ) -> String {
    "\u{1b}[\(row);\(column)H"
      + command(
        "a=p,i=\(id),p=\(placement),x=\(srcX),y=\(srcY),w=\(srcW),h=\(srcH),X=\(offsetX),Y=\(offsetY),z=\(z),C=1,q=1"
      )
  }

  /// Deletes one placement of image `id`, keeping the image data.
  public static func deletePlacement(id: UInt32, placement: UInt32) -> String {
    command("a=d,d=i,i=\(id),p=\(placement),q=2")
  }

  /// Deletes image `id` with all its placements and frees its data.
  public static func deleteImage(id: UInt32) -> String {
    command("a=d,d=I,i=\(id),q=2")
  }

  /// Deletes every placement, keeping the image data.
  public static func deleteAllPlacements() -> String {
    command("a=d,d=a,q=2")
  }

  /// Deletes every placement and frees all image data.
  public static func deleteEverything() -> String {
    command("a=d,d=A,q=2")
  }

  private static func command(_ control: String, payload: String? = nil) -> String {
    let body = payload.map { "\(control);\($0)" } ?? control
    return "\u{1b}_G\(body)\u{1b}\\"
  }
}
