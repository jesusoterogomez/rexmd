import Testing
@testable import RexmdTerminal

@Suite struct KittyTests {
  @Test func transmit() {
    #expect(Kitty.transmitShared(id: 7, width: 2400, height: 512, shmName: "/rexmd-1-1")
      == "\u{1b}_Ga=t,f=32,s=2400,v=512,t=s,i=7,q=1;L3JleG1kLTEtMQ==\u{1b}\\")
  }

  @Test func place() {
    #expect(Kitty.place(id: 7, placement: 1, row: 4, srcX: 0, srcY: 100, srcW: 2400, srcH: 412, offsetX: 0, offsetY: 9, z: 0)
      == "\u{1b}[4;1H\u{1b}_Ga=p,i=7,p=1,x=0,y=100,w=2400,h=412,X=0,Y=9,z=0,C=1,q=1\u{1b}\\")
  }

  @Test func deletes() {
    #expect(Kitty.deletePlacement(id: 7, placement: 1) == "\u{1b}_Ga=d,d=i,i=7,p=1,q=2\u{1b}\\")
    #expect(Kitty.deleteImage(id: 7) == "\u{1b}_Ga=d,d=I,i=7,q=2\u{1b}\\")
  }

  @Test func leaveRestoresWrapAndScreen() {
    #expect(TerminalModes.leave.hasSuffix("\u{1b}[?7h\u{1b}[?25h\u{1b}[?1049l"))
  }
}
