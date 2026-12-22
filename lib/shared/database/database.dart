library;

export 'database_manager.dart' show DatabaseManager, DatabaseInitState;

export 'database_providers.dart'
    show
        databaseManagerProvider,
        databaseInitializedProvider,
        databaseStatisticsProvider;

export '../../core/database/connection_pool_holder.dart' show ConnectionPoolHolder;

export '../../core/database/connection_pool.dart' show ConnectionPool;

export '../../core/database/data_source.dart'
    show
        DataSource,
        BaseDataSource,
        DataSourceState,
        DataSourceType,
        DataSourceHealth,
        DataSourceInfo,
        HealthStatus;

export '../../core/database/data_source_types.dart' show HealthCheckResult;

export '../../features/prompt/database/datasources/danbooru_tag_data_source.dart'
    show DanbooruTagRecord, TagCategory;

export '../../features/prompt/database/services/services.dart';
