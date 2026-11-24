class AddReconcileAmoOrderStatusesSchedule < ActiveRecord::Migration[7.1]
  TASK_TYPE = "reconcile_amo_order_statuses"
  SCHEDULE = "0 */3 * * *"

  def up
    return unless table_exists?(:cron_schedules)

    execute <<~SQL.squish
      INSERT INTO cron_schedules (task_type, schedule, enabled, created_at, updated_at)
      VALUES ('#{TASK_TYPE}', '#{SCHEDULE}', TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      ON CONFLICT (task_type) DO UPDATE SET
        schedule = EXCLUDED.schedule,
        enabled = TRUE,
        updated_at = CURRENT_TIMESTAMP
    SQL
  end

  def down
    return unless table_exists?(:cron_schedules)

    execute "DELETE FROM cron_schedules WHERE task_type = '#{TASK_TYPE}'"
  end
end
