// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
#pragma once
#include <QPointer>
#include <QWidget>
#include <QString>
#include "include/desgrana_bridge.h"
#include <map>
#include <memory>
#include <vector>

class QDragEnterEvent;
class QDragLeaveEvent;
class QDropEvent;
class QFrame;
class QLabel;
class QLineEdit;
class QMenuBar;
class QProgressBar;
class QPushButton;
class QScrollArea;
class QThread;
class SplitWorker;

class DesgranaWindow : public QWidget {
    Q_OBJECT
public:
    explicit DesgranaWindow(QWidget *parent = nullptr);

protected:
    void dragEnterEvent(QDragEnterEvent *) override;
    void dragLeaveEvent(QDragLeaveEvent *) override;
    void dropEvent(QDropEvent *) override;
    bool eventFilter(QObject *obj, QEvent *event) override;

private slots:
    void browseOutput();
    void browseSession();
    void startSplit();
    void onProgress(int take, int total, double fraction);
    void onSplitDone(int silentSkipped, int keptMono, int keptStereo);
    void onSplitError(const QString &msg);
    void onSplitCancelled();
    void onSessionNameChanged(const QString &name);
    void openPreferences();
private:
    QMenuBar *buildMenuBar();
    void buildIdlePage();
    void buildReadyPage();
    void buildSplittingPage();
    void buildDonePage();

    void loadSession(const QString &path);
    void loadSnap(const QString &snapPath);
    void showSnapHint();
    void switchToPage(int index);
    void showIdle(const QString &error = {});
    void showReady();
    void showSplitting();
    void showDone(int keptMono, int keptStereo, int silentSkipped);
    struct Track {
        int     left;
        int     right;  // 0 for a mono track
        QString label;
    };
    std::vector<Track> sessionTracks() const;
    void populateChannelList();
    void handleChannelRowClick(QWidget *row);
    void updateOutputPath();
    void checkOutputExists();
    QString outputPath() const;
    void checkForUpdate();
    void applyDynamicStyles();
    void changeEvent(QEvent *e) override;
    void closeEvent(QCloseEvent *e) override;

    // State machine (pages shown/hidden directly - QStackedWidget always sizes to
    // the largest page and cannot shrink when switching to a smaller one)
    int m_currentPage = -1;

    // Idle page
    QWidget *m_idlePage;
    QFrame  *m_dropZoneFrame;
    QLabel  *m_idleErrorLabel;

    // Ready page
    QWidget     *m_readyPage;
    QLineEdit   *m_sessionNameEdit;
    QLabel      *m_snapHintLabel = nullptr;
    QWidget     *m_snapSuggestRow = nullptr;
    QLabel      *m_snapSuggestLabel = nullptr;
    QScrollArea *m_channelScroll;
    QWidget     *m_channelContainer = nullptr;
    std::map<int, QLabel*> m_badgeLabels;
    std::map<int, QLabel*> m_chnumLabels;
    QLabel      *m_statusLabel = nullptr;
    QLabel      *m_outputPathLabel;
    QString      m_outputParent;
    QString      m_folderName;
    bool         m_folderNameEdited = false;  // follows the session name until chosen
    QLabel      *m_outputWarningLabel;
    QLabel      *m_lowDiskWarningLabel = nullptr;
    QPushButton *m_browseBtn;
    QPushButton *m_splitBtn;

    // Splitting page
    QWidget      *m_splittingPage;
    QProgressBar *m_progress;
    QLabel       *m_splittingLabel;
    QPushButton  *m_cancelBtn;
    QPointer<SplitWorker> m_worker;
    QPointer<QThread>     m_splitThread;

    // Done page
    QWidget     *m_donePage;
    QLabel      *m_summaryLabel;
    QLabel      *m_silentLabel;
    QPushButton *m_openDirBtn;
    int          m_silentSkipped = 0;

    // Persistent update notification
    QLabel *m_updateLabel;

    // Session data. Pairs and names live in the bridge session; shared with the
    // split worker so a running split keeps it alive.
    std::shared_ptr<desgrana_session> m_session;
    QString  m_sessionPath;
    QString  m_suggestedSnap;
    QString m_sessionName;
    QString m_lastOutputPath;
    qint64  m_expectedOutputBytes = 0;  // ~size the extraction will write

    std::map<int, QWidget *> m_rowWidgets;

};
