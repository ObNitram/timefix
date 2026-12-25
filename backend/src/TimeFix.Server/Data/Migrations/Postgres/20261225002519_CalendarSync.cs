using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace TimeFix.Server.Data.Migrations.Postgres
{
    /// <inheritdoc />
    public partial class CalendarSync : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "Components",
                table: "Calendars",
                type: "character varying(64)",
                maxLength: 64,
                nullable: false,
                defaultValue: "VEVENT,VTODO,VJOURNAL");

            migrationBuilder.AddColumn<long>(
                name: "DataBytes",
                table: "Calendars",
                type: "bigint",
                nullable: false,
                defaultValue: 0L);

            migrationBuilder.AddColumn<int>(
                name: "ObjectCount",
                table: "Calendars",
                type: "integer",
                nullable: false,
                defaultValue: 0);

            migrationBuilder.AddColumn<long>(
                name: "Revision",
                table: "CalendarObjects",
                type: "bigint",
                nullable: false,
                defaultValue: 0L);

            migrationBuilder.AddColumn<int>(
                name: "Size",
                table: "CalendarObjects",
                type: "integer",
                nullable: false,
                defaultValue: 0);

            migrationBuilder.CreateTable(
                name: "CalendarChanges",
                columns: table => new
                {
                    CalendarId = table.Column<int>(type: "integer", nullable: false),
                    Revision = table.Column<long>(type: "bigint", nullable: false),
                    DeletedName = table.Column<string>(type: "character varying(256)", maxLength: 256, nullable: true)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_CalendarChanges", x => new { x.CalendarId, x.Revision });
                    table.ForeignKey(
                        name: "FK_CalendarChanges_Calendars_CalendarId",
                        column: x => x.CalendarId,
                        principalTable: "Calendars",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "CalendarProperties",
                columns: table => new
                {
                    CalendarId = table.Column<int>(type: "integer", nullable: false),
                    Name = table.Column<string>(type: "character varying(256)", maxLength: 256, nullable: false),
                    Xml = table.Column<string>(type: "text", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_CalendarProperties", x => new { x.CalendarId, x.Name });
                    table.ForeignKey(
                        name: "FK_CalendarProperties_Calendars_CalendarId",
                        column: x => x.CalendarId,
                        principalTable: "Calendars",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateIndex(
                name: "IX_CalendarObjects_CalendarId_Revision",
                table: "CalendarObjects",
                columns: new[] { "CalendarId", "Revision" });

            // Older objects come first, one revision each: a first
            // synchronization can then be cut into pages.
            // Extra dates and second rules were not part of the stored bounds:
            // without bounds, the object is examined by every query.
            migrationBuilder.Sql("""
                UPDATE "CalendarObjects" SET
                    "Size" = octet_length("Data"),
                    "Revision" = "Id";

                UPDATE "CalendarObjects" SET "FirstStartMs" = NULL, "LastEndMs" = NULL
                WHERE substr("Data", strpos("Data", 'BEGIN:' || "ComponentType")) ILIKE '%RDATE%'
                   OR substr("Data", strpos("Data", 'BEGIN:' || "ComponentType")) ILIKE '%RRULE:%RRULE:%';
                """);

            // Revisions now follow the clock.
            migrationBuilder.Sql("""
                UPDATE "Calendars" SET
                    "CTag" = (extract(epoch FROM now()) * 1000)::bigint,
                    "ObjectCount" = (SELECT COUNT(*) FROM "CalendarObjects" o WHERE o."CalendarId" = "Calendars"."Id"),
                    "DataBytes" = (SELECT COALESCE(SUM(o."Size"), 0) FROM "CalendarObjects" o WHERE o."CalendarId" = "Calendars"."Id");

                INSERT INTO "CalendarChanges" ("CalendarId", "Revision", "DeletedName")
                SELECT "Id", "CTag", NULL FROM "Calendars";
                """);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropTable(
                name: "CalendarChanges");

            migrationBuilder.DropTable(
                name: "CalendarProperties");

            migrationBuilder.DropIndex(
                name: "IX_CalendarObjects_CalendarId_Revision",
                table: "CalendarObjects");

            migrationBuilder.DropColumn(
                name: "Components",
                table: "Calendars");

            migrationBuilder.DropColumn(
                name: "DataBytes",
                table: "Calendars");

            migrationBuilder.DropColumn(
                name: "ObjectCount",
                table: "Calendars");

            migrationBuilder.DropColumn(
                name: "Revision",
                table: "CalendarObjects");

            migrationBuilder.DropColumn(
                name: "Size",
                table: "CalendarObjects");
        }
    }
}
