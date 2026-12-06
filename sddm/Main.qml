// Legacy SDDM test driver for tests/greeter.sh. Studio exports Scene.qml.
import QtQuick
import "Greeter.js" as Greeter

// Foamy Lock's login screen (SDDM 0.21, Qt 6): the lock's look from the
// snapshot that Lock Studio copied (theme.conf's `snapshot`, see
// Greeter.js), drawn by the lock's own LockLayout and elements, with
// SDDM's login in place of the lock's PAM.
//
// SDDM makes one view per screen, each with its own Main.qml, sized to the
// screen (QQuickView::SizeRootObjectToView), and sets these context
// properties on each (src/greeter/GreeterApp.cpp, addViewForScreen()):
// `sddm` (login(), loginFailed), `userModel` (lastUser), `sessionModel`
// (lastIndex), `config` (theme.conf's [General]) and `primaryScreen`
// (QGuiApplication::primaryScreen() == this view's screen, set once when
// the view is made). Every screen draws the look. The account and the
// field's chrome show on the view whose window has the keys (Window.active)
// and on SDDM's primary screen, so feedback shows where the user types even
// after the focus or the primary monitor changes.
//
// Each view has its own QML engine, so views share no state. Only the view
// with the keys submits; SDDM answers every view (loginFailed). A second
// submission from another screen while the first is still being checked is
// dropped by SDDM (Auth already running), and that view then shows the
// first attempt's result.
//
// Whatever the snapshot holds, the screen keeps a password field: a
// snapshot that doesn't parse, or a look Layout.js rejects, shows the
// default preset in the theme colours (Greeter.fallbackEntry), and a look
// that doesn't fit the screen falls back as on the lock (LockLayout).
Item {
  id: root

  // One of userModel's users, by role name.
  component Account: QtObject {
    required property string name
    required property string realName
  }

  // SDDM's context properties, read once here.
  readonly property var greeter: sddm
  readonly property var users: userModel
  readonly property var sessions: sessionModel
  readonly property bool primary: primaryScreen
  readonly property var parsed: Greeter.parseSnapshot(config.snapshot)
  readonly property var snapshot: parsed.snapshot
  readonly property string lastUser: Greeter.loginUser(snapshot, String(users.lastUser || ""), firstAccount)

  // userModel's real name for the last user ("" until known), and its
  // first user's name (the last resort for who logs in).
  property string lastUserRealName: ""
  property string firstAccount: ""

  function findRealName() {
    const first = accounts.count > 0 ? accounts.objectAt(0) as Account : null
    root.firstAccount = first ? first.name : ""
    for (let i = 0; i < accounts.count; i++) {
      const account = accounts.objectAt(i) as Account
      if (account && account.name === root.lastUser) {
        root.lastUserRealName = account.realName
        return
      }
    }
    root.lastUserRealName = ""
  }

  // The session Omarchy's theme picks: the uwsm one, else the last.
  function sessionIndex() {
    var names = []
    for (let i = 0; i < sessions.rowCount(); i++)
      names.push(sessions.data(sessions.index(i, 0), Qt.DisplayRole))
    return Greeter.sessionIndex(names, sessions.lastIndex)
  }

  function login(password) {
    scene.view.failureMessage = ""
    scene.view.authenticatingPassword = true
    greeter.login(root.lastUser, password, root.sessionIndex())
  }

  // SDDM refused the password: the field shows "Authentication failed (n)"
  // and takes the keys again, as on the lock.
  function loginFailed() {
    scene.view.authenticatingPassword = false
    scene.view.failedAttempts += 1
    scene.view.failureMessage = "Authentication failed"
    Qt.callLater(scene.view.forcePasswordFocus)
  }

  Component.onCompleted: {
    if (parsed.error !== "")
      console.warn("Foamy Lock login screen: " + parsed.error + "; showing the default look")
  }

  Connections {
    target: root.greeter
    function onLoginFailed() {
      root.loginFailed()
    }
  }

  // userModel's users by role name (name, realName), to find lastUser's.
  Instantiator {
    id: accounts
    model: root.users
    delegate: Account {}
    onObjectAdded: root.findRealName()
    onObjectRemoved: root.findRealName()
  }
  onLastUserChanged: findRealName()

  LoginScene {
    id: scene
    anchors.fill: parent
    snapshot: root.snapshot
    user: root.lastUser
    displayName: root.lastUserRealName
    primary: root.primary || Window.active
  }

  Connections {
    target: scene.view
    function onPasswordTextEdited(password) {
      scene.view.passwordText = password
    }
    function onClearFailureRequested() {
      scene.view.failureMessage = ""
    }
    function onSubmitPassword(password) {
      root.login(password)
    }
  }
}
