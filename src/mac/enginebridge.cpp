// SPDX-License-Identifier: GPL-2.0-or-later
#include "enginebridge.h"

#include <cerrno>
#include <cstdio>
#include <fcntl.h>
#include <unistd.h>

#include <QCoreApplication>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSocketNotifier>

#include "base/bittorrent/torrentcreationmanager.h"
#include "base/global.h"
#include "webui/api/apierror.h"
#include "webui/api/appcontroller.h"
#include "webui/api/logcontroller.h"
#include "webui/api/rsscontroller.h"
#include "webui/api/synccontroller.h"
#include "webui/api/torrentcreatorcontroller.h"
#include "webui/api/torrentscontroller.h"
#include "webui/api/transfercontroller.h"

namespace
{
    constexpr qsizetype MAX_REQUEST = 1024 * 1024;

    class EngineBridge final : public QObject
    {
public:
        explicit EngineBridge(IApplication *app);

private:
        void receive();
        QJsonValue dispatch(const QJsonObject &request);
        void expose(const QString &group, APIController *controller, const QStringList &actions);

        QHash<QString, APIController *> m_routes;
        QSocketNotifier m_input {STDIN_FILENO, QSocketNotifier::Read};
        QByteArray m_buffer;
    };

    EngineBridge::EngineBridge(IApplication *app)
        : QObject(qApp)
    {
        expose(u"torrents"_s, new TorrentsController(app, this), {
            u"info"_s, u"add"_s, u"parseMetadata"_s, u"fetchMetadata"_s, u"cancelFetchMetadata"_s,
            u"pieceStates"_s, u"pieceAvailability"_s, u"delete"_s, u"start"_s, u"stop"_s, u"recheck"_s,
            u"reannounce"_s, u"setForceStart"_s, u"rename"_s, u"setLocation"_s, u"files"_s, u"filePrio"_s,
            u"trackers"_s, u"addTrackers"_s, u"addPeers"_s, u"categories"_s, u"createCategory"_s,
            u"editCategory"_s, u"setCategory"_s, u"setShareLimits"_s,
            u"setTags"_s, u"toggleSequentialDownload"_s, u"toggleFirstLastPiecePrio"_s,
            u"increasePrio"_s, u"decreasePrio"_s, u"topPrio"_s, u"bottomPrio"_s
        });
        auto *creator = new BitTorrent::TorrentCreationManager(app, this);
        expose(u"creator"_s, new TorrentCreatorController(creator, app, this), {
            u"addTask"_s, u"status"_s, u"deleteTask"_s
        });
        expose(u"transfer"_s, new TransferController(app, this), {
            u"info"_s, u"speedLimitsMode"_s, u"toggleSpeedLimitsMode"_s
        });
        expose(u"app"_s, new AppController(app, this), {
            u"preferences"_s, u"setPreferences"_s, u"version"_s, u"buildInfo"_s
        });
        expose(u"sync"_s, new SyncController(app, this), {u"maindata"_s, u"torrentPeers"_s});
        expose(u"log"_s, new LogController(app, this), {u"main"_s});
        expose(u"rss"_s, new RSSController(app, this), {
            u"items"_s, u"addFeed"_s, u"refreshItem"_s, u"removeItem"_s, u"markAsRead"_s
        });

        // Closed pipes mean that the owner has gone away. Let the session save resume data.
        fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1);
        connect(&m_input, &QSocketNotifier::activated, this, &EngineBridge::receive);
    }

    void EngineBridge::expose(const QString &group, APIController *controller, const QStringList &actions)
    {
        for (const QString &action : actions)
            m_routes.insert(group + u'/' + action, controller);
    }

    QJsonValue EngineBridge::dispatch(const QJsonObject &request)
    {
        const QString route = request.value(u"route").toString();
        APIController *const controller = m_routes.value(route);
        if (!controller)
            throw RuntimeError(u"Unknown engine command."_s);

        StringMap params;
        const QJsonObject arguments = request.value(u"params").toObject();
        for (auto it = arguments.begin(); it != arguments.end(); ++it)
            params.insert(it.key(), it.value().toString());

        DataList files;
        const QString path = request.value(u"file").toString();
        if (!path.isEmpty())
        {
            QFile file(path);
            const QFileInfo info(file);
            if (!info.isFile() || (info.suffix().compare(u"torrent"_s, Qt::CaseInsensitive) != 0)
                || !file.open(QIODevice::ReadOnly))
            {
                throw RuntimeError(u"Cannot read the selected torrent file."_s);
            }
            constexpr qint64 MAX_SIZE = 100 * 1024 * 1024;
            const QByteArray data = file.read(MAX_SIZE + 1);
            if ((data.size() > MAX_SIZE) || (file.error() != QFileDevice::NoError))
                throw RuntimeError(u"Cannot load torrent file. The maximum size is 100 MiB."_s);

            files.append({info.fileName(), u"application/x-bittorrent"_s, data});
        }

        const APIResult result = controller->run(route.section(u'/', 1), params, files);
        const auto *regular = std::get_if<RegularAPIResult>(&result);
        if (!regular)
            throw RuntimeError(u"Unexpected file response."_s);

        if (regular->data.metaType() == QMetaType::fromType<QJsonDocument>())
        {
            const auto json = regular->data.value<QJsonDocument>();
            if (json.isArray())
                return json.array();
            return json.object();
        }
        return regular->data.toString();
    }

    void EngineBridge::receive()
    {
        // One newline-delimited JSON request at a time. Reads may split a UTF-8 sequence.
        char chunk[16384];
        const ssize_t count = ::read(STDIN_FILENO, chunk, sizeof(chunk));
        if ((count < 0) && ((errno == EAGAIN) || (errno == EINTR)))
            return;
        if (count <= 0)
        {
            m_input.setEnabled(false);
            QCoreApplication::quit();
            return;
        }

        m_buffer.append(chunk, count);
        while (true)
        {
            const qsizetype end = m_buffer.indexOf('\n');
            if (((end < 0) ? m_buffer.size() : end) > MAX_REQUEST)
            {
                QCoreApplication::quit();
                return;
            }
            if (end < 0)
                return;

            const QJsonDocument request = QJsonDocument::fromJson(m_buffer.left(end));
            m_buffer.remove(0, end + 1);
            QJsonObject reply;
            try
            {
                reply[u"result"_s] = dispatch(request.object());
            }
            catch (const Exception &error)
            {
                reply[u"error"_s] = error.message().isEmpty()
                        ? u"The engine rejected the request. Check the selection or look for a duplicate torrent."_s
                        : error.message();
            }

            const QByteArray line = QJsonDocument(reply).toJson(QJsonDocument::Compact) + '\n';
            if (std::fwrite(line.constData(), 1, line.size(), stdout) != static_cast<size_t>(line.size()))
            {
                QCoreApplication::quit();
                return;
            }
        }
    }
}

QObject *startEngineBridge(IApplication *app)
{
    return new EngineBridge(app);
}
